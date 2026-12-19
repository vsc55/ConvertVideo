<#
    Multiplex.psm1 - Union final de las pistas en un MKV.
    Espejo de process_multiplex.cmd. Mejora: copia los subtitulos del original si existen.
#>

function Resolve-CvMuxInputIndex {
    <#
        Indices de input del multiplex. El input 0 es el video; los N audios recodificados van como
        inputs 1..N; el ORIGINAL (subs/adjuntos/capitulos/audio copy) va al final. Devuelve {Orig;Chap}:
        Orig = indice del original (1 + N audios temporales); Chap = fuente de capitulos (el original si
        el video se recodifico, o el input 0 en modo copy, donde el propio video ya es el original).
    #>
    param([int]$TempAudioCount, [bool]$IsEncode)
    $orig = 1 + $TempAudioCount
    [pscustomobject]@{
        Orig = $orig
        Chap = $(if ($IsEncode) { $orig } else { 0 })
    }
}

function Get-CvSubtitleMapArgs {
    <#
        Args de mapeo de los SUBTITULOS del comando final, compartidos por el multiplex y la ejecucion
        en una pasada. Por cada sub (en orden): -map <ii>:<si>? + language + title ('Forzados' si forzado,
        '' si completo) + disposition (default/forced/'0') + codec por pista ('-c:s:N' = 'srt' si el sub
        se convierte a SubRip, 'copy' si no). El indice de salida (:s:N) va 0..K-1.
        $InputIndex = input que aporta los subs EMBEBIDOS (0 en una pasada; el original en el multiplex).
        Cada sub puede traer '.InputIndex' (input propio, p.ej. un temporal rescatado) y '.File' (si es un
        fichero externo -> se mapea su pista 0). '.ToSrt' -> '-c:s:N srt'. PURA. Vacio -> array vacio.
    #>
    param($Subtitles, [int]$InputIndex)
    $a  = @()
    $oi = 0
    foreach ($s in @($Subtitles | Where-Object { $_ })) {
        $ii = if ($s.PSObject.Properties['InputIndex'] -and $null -ne $s.InputIndex) { [int]$s.InputIndex } else { $InputIndex }
        $si = if ($s.PSObject.Properties['File'] -and "$($s.File)") { 0 } else { [int]$s.Index }   # fichero externo = pista 0
        $a += @('-map', ("{0}:{1}?" -f $ii, $si))
        $a += @(('-metadata:s:s:{0}' -f $oi), ("language={0}" -f $(if ($s.Lang) { $s.Lang } else { 'und' })))
        $a += @(('-metadata:s:s:{0}' -f $oi), ("title={0}" -f $(if ($s.Forced) { 'Forzados' } else { '' })))
        $disp = @(); if ($s.Default) { $disp += 'default' }; if ($s.Forced) { $disp += 'forced' }
        $a += @(('-disposition:s:{0}' -f $oi), $(if ($disp.Count -gt 0) { $disp -join '+' } else { '0' }))
        $a += @(('-c:s:{0}' -f $oi), $(if ($s.PSObject.Properties['ToSrt'] -and [bool]$s.ToSrt) { 'srt' } else { 'copy' }))
        $oi++
    }
    return ,$a
}

function Resolve-CvSubtitleInputs {
    <#
        Para los subtitulos con FICHERO EXTERNO ('.File', p.ej. un temporal rescatado con mkvextract) asigna
        un '-i' propio a partir de $NextInput y les fija '.InputIndex'. Devuelve @{ Inputs = @('-i',file,...)
        en orden; Subs = [subs, los externos ya con .InputIndex] }. Los subs EMBEBIDOS (sin .File) se
        devuelven sin tocar (usaran el InputIndex base del emisor). PURA (no toca disco).
    #>
    param($Subtitles, [int]$NextInput)
    $inputs = @()
    $subs   = @()
    $idx    = $NextInput
    foreach ($s in @($Subtitles | Where-Object { $_ })) {
        if ($s.PSObject.Properties['File'] -and "$($s.File)") {
            $inputs += @('-i', "$($s.File)")
            $s2 = $s.PSObject.Copy(); $s2 | Add-Member -NotePropertyName InputIndex -NotePropertyValue $idx -Force
            $subs += $s2
            $idx++
        } else {
            $subs += $s
        }
    }
    return @{ Inputs = @($inputs); Subs = @($subs) }
}

function Get-CvAttachmentMapArgs {
    <#
        Args de mapeo de los ADJUNTOS elegidos del comando final, compartidos por el multiplex y la
        ejecucion en una pasada. Por cada adjunto: -map <InputIndex>:<index>? + filename/mimetype
        RE-FIJADOS (el '-map_metadata -1' los borra y Matroska EXIGE 'filename'). $InputIndex = input que
        los aporta (0 en una pasada; el original en el multiplex). PURA. Vacio -> array vacio.
    #>
    param($Attachments, [int]$InputIndex)
    $a  = @()
    $aj = 0
    foreach ($att in @($Attachments | Where-Object { $_ })) {
        $a += @('-map', ("{0}:{1}?" -f $InputIndex, [int]$att.index))
        $fn = "$(Get-Tag $att 'filename')"; $mt = "$(Get-Tag $att 'mimetype')"
        if ($fn) { $a += @(('-metadata:s:t:{0}' -f $aj), ("filename={0}" -f $fn)) }
        if ($mt) { $a += @(('-metadata:s:t:{0}' -f $aj), ("mimetype={0}" -f $mt)) }
        $aj++
    }
    return ,$a
}

function Get-CvMultiplexArgs {
    <#
        Construye (PURO: sin ejecutar ni tocar disco) el array de argumentos ffmpeg del multiplexado a
        partir de un PLAN con las piezas ya resueltas (las decisiones de I/O —que temporal de video/audio
        existe— las toma Invoke-Multiplex y las pasa aqui). El Plan tiene:
          File; Out; VideoSrc; Vmap; TempAudio[]; CopyAudio[]; LegacyCopy; Subs[]; KeepAtt[];
          OrigInput; ChapInput; NeedOrig; HasSubs.
        Golden-testeable. El mapeo de subs/adjuntos usa la misma fuente unica que la una-pasada.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Info, [Parameter(Mandatory)]$Plan)
    $ffArgs = @('-hide_banner','-y','-threads',"$($Context.Threads)")
    # Una fuente sin pts (AVI: Resolve-CvVideoCopySource) los necesita rellenados en CADA entrada que
    # la lee, o copiar su video a MKV falla ("Can't write packet with unknown timestamp"). Solo rellena
    # los que faltan; a un temporal propio (MKV) no se le pone.
    $srcIn = $(if ([bool]$Plan.GenPts) { @('-fflags','+genpts','-i',$Plan.File) } else { @('-i',$Plan.File) })
    $ffArgs += $(if ("$($Plan.VideoSrc)" -eq "$($Plan.File)") { $srcIn } else { @('-i',$Plan.VideoSrc) })   # input 0 = video
    foreach ($a in $Plan.TempAudio) { $ffArgs += @('-i', "$($a.File)") }    # inputs 1..M = audios recodificados
    if ($Plan.NeedOrig) { $ffArgs += $srcIn }                               # input N = original (subs/adjuntos/capitulos/audio copy)
    $nextIn = 1 + $Plan.TempAudio.Count + $(if ($Plan.NeedOrig) { 1 } else { 0 })
    # Los subtitulos NUNCA salen de la misma entrada que un audio o un video: ffmpeg sigue leyendo la
    # entrada que trae subtitulos (pocos paquetes y muy separados) por delante de las demas, y lo que
    # venga con ellos se escribe lejos de su video (medido: el audio, hasta 157 s en 3 min). Al saltar,
    # el reproductor cae en un video sin su audio y se queda MUDO. Pasa si el audio se COPIA del
    # original (sale de OrigInput, igual que los subs): entonces los subs embebidos van por una entrada
    # propia, el original otra vez. Con el audio recodificado (temporal aparte) OrigInput solo da subs.
    $audioDelOrig = ($Plan.TempAudio.Count -eq 0) -and ((@($Plan.CopyAudio).Count -gt 0) -or ([bool]$Plan.LegacyCopy -and [bool]$Plan.HasOrigAudio))
    $subEmb = @(@($Plan.Subs) | Where-Object { $_ -and -not ($_.PSObject.Properties['File'] -and "$($_.File)") })
    $subsInput = $Plan.OrigInput
    if ($Plan.NeedOrig -and $audioDelOrig -and $subEmb.Count -gt 0) {
        $ffArgs += $srcIn                                                   # input N+1 = original, solo para sus subtitulos
        $subsInput = $nextIn
        $nextIn++
    }
    # Subtitulos con fichero externo (rescatados a temporal): un input propio a partir del siguiente libre
    # (video + audios recodificados + original [+ original para subs]). Resolve-CvSubtitleInputs fija su .InputIndex.
    $subIn  = Resolve-CvSubtitleInputs -Subtitles $Plan.Subs -NextInput $nextIn
    $ffArgs += @($subIn.Inputs)

    # Limpiar TODOS los metadatos heredados de una sola vez: '-map_metadata -1' global tambien
    # vacia los tags de cada pista (ENCODER/_STATISTICS obsoletos que se copian al recodificar el
    # video, VENDOR_ID/HANDLER_NAME que anade el contenedor .m4a). '-fflags +bitexact' evita
    # ademas que ffmpeg escriba su propia etiqueta ENCODER global. Despues re-fijamos solo lo
    # que queremos (titulo/idioma/disposition). '-map_chapters' conserva los capitulos del original.
    $ffArgs += @('-map_metadata','-1','-fflags','+bitexact','-map_chapters',"$($Plan.ChapInput)")
    $ffArgs += @('-metadata','title=')

    # mapeo video: titulo en blanco, idioma indefinido. Encode -> '0:v:0'; copy -> pista elegida por
    # su indice absoluto ('0:<VideoIndex>') salvo desconocido, que cae a '0:v:0'.
    $ffArgs += @('-map',$Plan.Vmap,'-metadata:s:v','title=','-metadata:s:v','language=und')

    # ----- AUDIO (multipista) -----
    # La lista ya viene con la DEFAULT primero (la ordena el worker). Se mapea cada pista, se fija el
    # idioma y la disposition (default segun el flag). El TITULO lo resuelve Resolve-CvAudioTitle:
    # por defecto en BLANCO; si encode.audioKeepTitle=$true, el del ORIGEN (por indice de la pista).
    $ao = 0
    if ($Plan.TempAudio.Count -gt 0) {
        # Audios recodificados: cada uno es el input ($ao+1), pista a:0 de ese input.
        foreach ($a in $Plan.TempAudio) {
            $ffArgs += @('-map', ("{0}:a:0" -f ($ao + 1)))
            $ffArgs += @(('-metadata:s:a:{0}' -f $ao), ("language={0}" -f $(if ($a.Lang) { $a.Lang } else { 'und' })))
            $ffArgs += @(('-metadata:s:a:{0}' -f $ao), ("title={0}" -f (Resolve-CvAudioTitle -Keep $Context.AudioKeepTitle -Info $Info -Index ([int]$a.Index))))
            $ffArgs += @(('-disposition:a:{0}' -f $ao), $(if ($a.Default) { 'default' } else { '0' }))
            $ao++
        }
    }
    elseif ($Plan.CopyAudio.Count -gt 0) {
        # Audios en COPIA: por indice absoluto del original (input OrigInput), sin recodificar.
        foreach ($a in $Plan.CopyAudio) {
            $ffArgs += @('-map', ("{0}:{1}?" -f $Plan.OrigInput, [int]$a.Index))
            $ffArgs += @(('-metadata:s:a:{0}' -f $ao), ("language={0}" -f $(if ($a.Lang) { $a.Lang } else { 'und' })))
            $ffArgs += @(('-metadata:s:a:{0}' -f $ao), ("title={0}" -f (Resolve-CvAudioTitle -Keep $Context.AudioKeepTitle -Info $Info -Index ([int]$a.Index))))
            $ffArgs += @(('-disposition:a:{0}' -f $ao), $(if ($a.Default) { 'default' } else { '0' }))
            $ao++
        }
    }
    elseif ($Plan.HasOrigAudio) {
        # copy CLASICO (monopista): primera pista de audio del ORIGINAL (input OrigInput), conservando sus
        # metadatos. OJO: NO es siempre el input 0 — con vídeo RECODIFICADO el input 0 es el temporal de
        # vídeo (creado con -an, sin pista de audio), y el original va en OrigInput. Usar 0 aqui hacia
        # fallar ffmpeg ("Stream map '0:a:0' matches no streams") en el combo recodificar-video + copy-audio.
        # Solo se emite si el original TIENE audio; una fuente MUDA da salida solo-vídeo (si no, tanto el
        # -map como el -map_metadata:s:a:0 apuntarian a un stream inexistente y ffmpeg abortaria con -22).
        $ffArgs += @('-map', ("{0}:a:0?" -f $Plan.OrigInput), '-map_metadata:s:a:0', ("{0}:s:a:0" -f $Plan.OrigInput))
    }

    # mapeo subtitulos (idioma + titulo Forzados/'' + disposition + codec por pista) y adjuntos
    # (filename/mimetype), fuente unica compartida con la ejecucion en una pasada. Los subs EMBEBIDOS
    # vienen del original; los rescatados, de su input externo (.InputIndex ya fijado). El codec de subs
    # va por pista ('-c:s:N srt|copy' dentro de Get-CvSubtitleMapArgs), asi que no hay '-c:s copy' global.
    $ffArgs += (Get-CvSubtitleMapArgs   -Subtitles $subIn.Subs     -InputIndex $subsInput)
    $ffArgs += (Get-CvAttachmentMapArgs -Attachments $Plan.KeepAtt -InputIndex $Plan.OrigInput)

    $ffArgs += @('-c:v','copy','-c:a','copy')
    # Marca en la SALIDA que el video es el ORIGINAL porque recodificarlo no compensaba
    # (encode.video.keepOriginalIfBigger). Es la unica forma de saberlo despues: el job ya no existe
    # cuando la cola ensena la fila como 'Hecho', y la ventana lo lee de aqui con un ffprobe.
    if ([bool]$Plan.VideoFromSource) { $ffArgs += @('-metadata', 'CV_VIDEO=original') }
    if ($Plan.KeepAtt.Count -gt 0) { $ffArgs += @('-c:t','copy') }
    # Modo pruebas: acotar la salida final. Imprescindible en perfil copy (el video se copia del
    # original a longitud COMPLETA, mientras el audio recodificado ya viene a TestLimit); tambien
    # recorta subtitulos/capitulos al mismo tramo. En encode el video ya es corto (-t es inocuo).
    if ($Context.TestLimit -gt 0) { $ffArgs += @('-t',"$($Context.TestLimit)") }
    $ffArgs += @('-f','matroska',$Plan.Out)
    return ,$ffArgs
}

function Invoke-Multiplex {
    <#
        Une video (temporal recodificado o el original si es copy) + audio (m4a) en Convertido\<name>_fix.mkv.
        Devuelve $true si crea la salida. Resuelve las decisiones de I/O (que temporales existen) y delega
        la construccion del comando en Get-CvMultiplexArgs (puro, golden-testeable).
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)]$Info,
        [bool]$VideoSkipped = $false,
        [bool]$AudioSkipped = $false,
        $Subtitles = @(),
        # Pistas de audio a incluir (multipista): [{Source='temp'|'copy'; File; Index; Lang; Title; Default}].
        # La DEFAULT va PRIMERO (asi las ordena el worker). Vacio + AudioSkipped -> copy clasico de 0:a:0.
        $AudioTracks = @(),
        [int]$VideoIndex = -1,
        # El video es el ORIGINAL porque recodificarlo no compensaba (no porque el perfil sea copy):
        # se marca en la salida para que la cola lo pueda ensenar despues.
        [bool]$VideoFromSource = $false,
        # Adjuntos ya elegidos por el plan (Resolve-CvRenderSpec .Attachments). $null = elegirlos aqui;
        # el worker los pasa para no repetir la eleccion ni sus lineas del log.
        $Attachments = $null
    )
    $name  = [System.IO.Path]::GetFileNameWithoutExtension($File)
    $out   = Get-OutputPath $Context $name
    $part  = Get-CvPartialPath -Path $out      # se escribe aqui; el nombre final, al terminar
    $tmp   = Get-CvTempPaths -Context $Context -Name $name
    $vTmp  = $tmp.Video

    # Fuente de video: recodificado si existe, si no el original (caso copy).
    $videoSrc = if (Test-Path -LiteralPath $vTmp) { $vTmp } else { $File }

    # Pistas de audio: recodificadas (temporal por pista) vs copia (indice del original).
    $audioT    = @($AudioTracks | Where-Object { $_ })
    $tempAudio = @($audioT | Where-Object { "$($_.Source)" -eq 'temp' -and (Test-Path -LiteralPath "$($_.File)") })
    $copyAudio = @($audioT | Where-Object { "$($_.Source)" -eq 'copy' })
    # copy CLASICO (sin lista de pistas): AudioSkipped y ninguna pista -> se copia 0:a:0 del original.
    $legacyCopy = (($audioT.Count -eq 0) -and $AudioSkipped)

    # Subtitulos seleccionados en la fase preparar (filtramos posibles nulos del JSON). Los ilegibles
    # marcados 'Rescue' (WEBVTT) se extraen con mkvextract a temporales ANTES del comando; se anaden como
    # inputs extra y ffmpeg los convierte a srt. Fail-soft por pista. Se borran al terminar ($sx.Temps).
    $sx      = Invoke-CvSubtitleExtract -Context $Context -File $File -Subtitles @($Subtitles | Where-Object { $_ })
    # Los rescatados se borran PASE LO QUE PASE (finally): borrados solo tras ffmpeg, un fallo
    # antes -al montar los argumentos- los dejaba para siempre en %TEMP%.
    try {
        $subs    = @($sx.Subs)
        $hasSubs = $subs.Count -gt 0
        # Adjuntos del original a conservar (fuentes/caratulas segun config; por defecto ninguno).
        $keepAtt = if ($null -ne $Attachments) { @($Attachments) } else { @(Select-Attachments -Context $Context -Info $Info) }

        # El original ($File) hace falta como input si aporta subtitulos/adjuntos, si el video se recodifico
        # (el intermedio se creo con -map_chapters -1, asi que los CAPITULOS se toman del original), o si hay
        # audio en modo COPIA (se toma del original) o el copy clasico 0:a:0. En copy el video ya es el
        # original (input 0). Los audios recodificados van como inputs 1..M (uno por pista).
        $isEncode = (Test-Path -LiteralPath $vTmp)
        $needCopyAudio = ($copyAudio.Count -gt 0) -or $legacyCopy
        $needOrig = $hasSubs -or ($keepAtt.Count -gt 0) -or $isEncode -or $needCopyAudio
        # Indices de input (original / fuente de capitulos): Resolve-CvMuxInputIndex.
        $mi = Resolve-CvMuxInputIndex -TempAudioCount $tempAudio.Count -IsEncode $isEncode
        # mapeo video: encode -> '0:v:0'; copy -> pista elegida por indice absoluto (o '0:v:0' si desconocido).
        $vmap = if ($isEncode -or ($VideoIndex -lt 0)) { '0:v:0' } else { "0:$VideoIndex" }

        $plan = [pscustomobject]@{
            File       = $File
            Out        = $part
            VideoSrc   = $videoSrc
            Vmap       = $vmap
            TempAudio  = $tempAudio
            CopyAudio  = $copyAudio
            LegacyCopy = $legacyCopy
            Subs       = $subs
            KeepAtt    = $keepAtt
            OrigInput  = $mi.Orig
            ChapInput  = $mi.Chap
            NeedOrig   = $needOrig
            HasSubs    = $hasSubs
            # ¿El original tiene audio? (para el copy clásico: una fuente MUDA da salida solo-vídeo).
            HasOrigAudio = (@(Get-AudioStreams -Info $Info).Count -gt 0)
            VideoFromSource = [bool]$VideoFromSource
            # Fuente sin pts (AVI): -fflags +genpts en sus entradas (Resolve-CvVideoCopySource).
            GenPts     = [bool](Resolve-CvVideoCopySource -Context $Context -Info $Info -VideoIndex $VideoIndex).GenPts
        }
        $ffArgs = Get-CvMultiplexArgs -Context $Context -Info $Info -Plan $plan

        Start-CvStep $Context 'MULTIPLEX' (Get-CvText -Key 'mx.uniendo')
        $code = Invoke-ToolShow -Exe $Context.FFmpeg -Arguments $ffArgs -Context $Context
    } finally {
        foreach ($t in @($sx.Temps)) { if (Test-Path -LiteralPath $t) { Remove-Item -Force -LiteralPath $t -ErrorAction SilentlyContinue } }
    }
    $ok = (($code -eq 0) -and (Test-Path -LiteralPath $part) -and ((Get-Item -LiteralPath $part).Length -gt 0))
    $mbTxt = if ($ok) { Get-CvText -Key 'mx.mb' -Values @((Format-CvMb -Bytes (Get-Item -LiteralPath $part).Length)) } else { '' }
    Stop-CvStep $Context 'MULTIPLEX' $ok -Extra $mbTxt -OkMsg (Get-CvText -Key 'mx.ok' -Values @((Split-Path $out -Leaf), $mbTxt)) -FailMsg (Get-CvText -Key 'vd.run.codigo' -Values @($code))
    if (-not $ok) {
        # Borrar el .part: ni se da por bueno ni estorba al reintento.
        if (Test-Path -LiteralPath $part) { Remove-Item -Force -LiteralPath $part -ErrorAction SilentlyContinue }
        return $false
    }
    # Etiquetas DURATION fuera, la marca del video original si toca (esa limpieza la borra con todo
    # lo demas) y, solo entonces, el nombre final.
    Complete-CvOutput -Context $Context -Part $part -Final $out -VideoMark:$VideoFromSource
    return $true
}

function Get-CvVideoSwapArgs {
    <#
        PURO. Comando para CAMBIARLE a una salida ya hecha su pista de video por la del ORIGINAL,
        dejando todo lo demas (audio, subtitulos, adjuntos, capitulos) tal cual: todo se copia, no se
        recodifica nada. Es lo que permite aplicar 'si engorda, quedate el original' cuando el
        fichero final ya esta escrito de una sola pasada.

        El video entra por el input 1 (el original), el audio por el 0 (la salida ya hecha) y los
        subtitulos por el 2 (la salida ya hecha OTRA VEZ): nunca en la misma entrada que el audio, o
        ffmpeg escribe el audio lejos de su video y al saltar el reproductor se queda mudo (ver
        Get-CvMultiplexArgs; medido en una pelicula: el audio, hasta 2,8 GB lejos). Adjuntos, metadatos
        y capitulos no son paquetes: siguen del 0. Al video se le re-fija idioma/titulo como hace el
        multiplex, para que no arrastre los del origen, y se marca el fichero (CV_VIDEO) igual que en el
        camino por etapas.
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$OutFile,
        [Parameter(Mandatory)][string]$SrcFile,
        [Parameter(Mandatory)][string]$TmpFile,
        [int]$VideoIndex = -1,
        # La fuente no trae pts (AVI, Resolve-CvVideoCopySource): se rellenan en SU entrada.
        [bool]$GenPts = $false
    )
    $vmap = $(if ($VideoIndex -ge 0) { "1:{0}" -f $VideoIndex } else { '1:v:0' })
    $a = @('-hide_banner', '-y')
    if ([int]$Context.Threads -gt 0) { $a += @('-threads', "$($Context.Threads)") }
    $a += @('-i', $OutFile)
    if ($GenPts) { $a += @('-fflags', '+genpts') }
    $a += @('-i', $SrcFile, '-i', $OutFile)
    $a += @('-map', $vmap, '-map', '0:a?', '-map', '2:s?', '-map', '0:t?')
    $a += @('-map_metadata', '0', '-map_chapters', '0')
    $a += @('-metadata:s:v', 'title=', '-metadata:s:v', 'language=und')
    $a += @('-metadata', 'CV_VIDEO=original')
    $a += @('-c', 'copy', '-f', 'matroska', $TmpFile)
    return ,$a
}

function Invoke-CvVideoSwap {
    <#
        Le cambia a la salida su video por el del ORIGINAL (remux, sin recodificar) y la sustituye.
        Devuelve $true si la salida quedo cambiada; si algo falla, se deja la salida como estaba (que
        es valida: solo ocupa mas de lo que nos gustaria).
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$File,
        [Parameter(Mandatory)][string]$OutFile,
        [int]$VideoIndex = -1,
        [bool]$GenPts = $false
    )
    # El remux se escribe en el .part de la salida, JUNTO a ella: asi sustituirla es renombrar. Con el
    # temporal en Proceso\ -que puede estar en otro disco (paths.*)- 'mover' era COPIAR el fichero
    # entero con el nombre final, y habiendo borrado ya la salida buena antes de empezar.
    $tmp  = Get-CvPartialPath -Path $OutFile
    if (Test-Path -LiteralPath $tmp) { Remove-Item -Force -LiteralPath $tmp -ErrorAction SilentlyContinue }
    $ffArgs = Get-CvVideoSwapArgs -Context $Context -OutFile $OutFile -SrcFile $File -TmpFile $tmp -VideoIndex $VideoIndex -GenPts $GenPts
    Start-CvStep $Context 'MULTIPLEX' (Get-CvText -Key 'mx.cambiando')
    $code = Invoke-ToolShow -Exe $Context.FFmpeg -Arguments $ffArgs -Context $Context
    $ok = (($code -eq 0) -and (Test-Path -LiteralPath $tmp) -and ((Get-Item -LiteralPath $tmp).Length -gt 0))
    if (-not $ok) {
        Stop-CvStep $Context 'MULTIPLEX' $false -FailMsg (Get-CvText -Key 'mx.swap.no' -Values @($code))
        if (Test-Path -LiteralPath $tmp) { Remove-Item -Force -LiteralPath $tmp -ErrorAction SilentlyContinue }
        return $false
    }
    $mbTxt = Get-CvText -Key 'mx.mb' -Values @((Format-CvMb -Bytes (Get-Item -LiteralPath $tmp).Length))
    Stop-CvStep $Context 'MULTIPLEX' $true -Extra $mbTxt -OkMsg (Get-CvText -Key 'mx.swap.ok' -Values @($mbTxt))
    # El mismo remate que el multiplex: etiquetas, marca y el nombre final (aqui, SUSTITUYENDO la
    # salida recodificada). Si no se puede renombrar, la salida buena sigue ahi, intacta.
    try {
        Complete-CvOutput -Context $Context -Part $tmp -Final $OutFile -VideoMark
    } catch {
        Write-CvLog 'MULTIPLEX' (Get-CvText -Key 'mx.swap.nosust' -Values @($_.Exception.Message))
        if (Test-Path -LiteralPath $tmp) { Remove-Item -Force -LiteralPath $tmp -ErrorAction SilentlyContinue }
        return $false
    }
    return $true
}

function Complete-CvOutput {
    <#
        Da por TERMINADA una salida escrita en su .part (Get-CvPartialPath): le limpia las etiquetas,
        le pone la marca de video original si toca y SOLO ENTONCES le da su nombre final. El orden
        importa: hasta el ultimo paso, el nombre final no existe, y el worker no lo da por hecho.

        Es el remate de los tres sitios que escriben la salida -el multiplexado por etapas, la una
        pasada y el cambio de video por el original-, que antes lo hacian cada uno a su manera.
    #>
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$Part,
        [Parameter(Mandatory)][string]$Final,
        [switch]$VideoMark
    )
    Remove-CvMkvTags -Context $Context -File $Part
    if ($VideoMark) { Set-CvMkvVideoMark -Context $Context -File $Part }
    # Misma carpeta: es un renombrado, no una copia. Si ya hay una salida (TEST_, rehacer a mano un
    # archivo convertido, o el cambio de video por el original) se SUSTITUYE de golpe
    # (Move-CvFileOver): con 'Move-Item -Force' se borraba primero la que habia, y si el renombrado
    # fallaba -el antivirus mirando el .part- no quedaba ninguna de las dos.
    [void](Move-CvFileOver -Source $Part -Target $Final)
}

function Set-CvMkvVideoMark {
    <#
        Vuelve a poner en la salida la marca de que su video es el ORIGINAL (CV_VIDEO), DESPUES de la
        limpieza de etiquetas. Hace falta porque Remove-CvMkvTags borra TODAS las etiquetas del MKV
        ('mkvpropedit --tags all:', que es como se quitan los DURATION que escribe el muxer de
        ffmpeg) y se llevaba tambien la marca que acababa de escribir el multiplex -MEDIDO: ffmpeg la
        escribia y el fichero acababa sin ella-.

        Sin limpieza de etiquetas (postprocess.stripTags = false) no hay nada que reponer: la que
        escribio ffmpeg sigue ahi. Sin mkvpropedit disponible, tampoco se limpio nada. Fail-soft: la
        marca es informativa (la cola la ensena), asi que un fallo aqui no invalida la conversion.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File)
    if (-not $Context.StripTags) { return }
    $mpe = "$($Context.MkvPropEdit)"
    if ([string]::IsNullOrWhiteSpace($mpe) -or -not (Test-Path -LiteralPath $mpe)) { return }
    $xml = Join-Path $Context.Proceso ("{0}.tags.xml" -f [System.IO.Path]::GetFileNameWithoutExtension($File))
    try {
        $texto = @(
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Tags>'
            '  <Tag>'
            '    <Simple>'
            '      <Name>CV_VIDEO</Name>'
            '      <String>original</String>'
            '    </Simple>'
            '  </Tag>'
            '</Tags>'
        ) -join [Environment]::NewLine
        [void](Save-CvTextFile -Path $xml -Text $texto)
        $r = Invoke-ToolCapture -Exe $mpe -Arguments @($File, '--tags', ("global:{0}" -f $xml)) -Context $Context
        if ($r.ExitCode -ne 0) { Write-CvLog 'MULTIPLEX' (Get-CvText -Key 'mx.marca.no' -Values @($r.ExitCode)) }
    } catch {
        Write-CvLog 'MULTIPLEX' (Get-CvText -Key 'mx.marca.no2' -Values @($_.Exception.Message))
    } finally {
        if (Test-Path -LiteralPath $xml) { Remove-Item -Force -LiteralPath $xml -ErrorAction SilentlyContinue }
    }
}

function Remove-CvMkvTags {
    <#
        Elimina TODAS las etiquetas del MKV con mkvpropedit (MKVToolNix), sin recodificar y
        conservando Cues/duracion/dispositions. Quita los tags 'DURATION' por pista que el
        muxer de ffmpeg escribe al cerrar el fichero (ffmpeg no tiene flag para omitirlos).
        Se controla con config 'postprocess.stripTags' y la ruta 'postprocess.mkvpropedit'.
    #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$File)
    if (-not $Context.StripTags) { return }
    $mpe = "$($Context.MkvPropEdit)"
    # Si no es un override manual y falta, descargar mkvtoolnix (y su extractor 7zr) la 1a vez.
    if ((-not (Test-Path -LiteralPath $mpe)) -and [string]::IsNullOrWhiteSpace("$($Context.MkvPropEditOverride)")) {
        $app = Get-CvAppDescriptor -Context $Context -Name 'mkvtoolnix'
        if ($app) { [void](Confirm-CvTool -Context $Context -Name 'mkvtoolnix' -Version "$($app.selected)") }
    }
    if ([string]::IsNullOrWhiteSpace($mpe) -or -not (Test-Path -LiteralPath $mpe)) {
        Write-CvLog 'MULTIPLEX' (Get-CvText -Key 'mx.mkvprop.no')
        return
    }
    Start-CvStep $Context 'MULTIPLEX' (Get-CvText -Key 'mx.limpiando')
    $r = Invoke-ToolCapture -Exe $mpe -Arguments @($File, '--tags', 'all:') -Context $Context
    Stop-CvStep $Context 'MULTIPLEX' ($r.ExitCode -eq 0) -OkMsg '[TAGS] - [OK] - Etiquetas eliminadas' -FailMsg ("[AVISO] - mkvpropedit devolvio codigo {0}; las etiquetas pueden seguir" -f $r.ExitCode)
}

Export-ModuleMember -Function *
