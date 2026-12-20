<#
    gui-convert-tests.ps1 - Bateria de la COLA: nucleo de datos (WorkerCore) + ventana (GuiConvert).

    Hermana de gui-tests.ps1 (que cubre setup). Aqui se prueba lo que sostiene a la ventana de la
    cola, y se prueba SIN codificar nada:

      DATOS   : sobre un ROOT temporal se siembra a mano lo que en la vida real deja el pipeline
                -videos en Original\, jobs, bloqueos vivos y caducados, salidas en Convertido\ y
                ficheros de estado de worker- y se comprueba que Get-CvQueueStatus saca de ahi el
                estado correcto de cada archivo, incluido el avance que publica un worker.
      VENTANA : se ABRE de verdad la cola y se lee sin raton (los controles llevan .Name: cvQueue /
                cvTotals / cvStart / cvStop / cvKill / cvLogPick), para comprobar que pinta una fila
                por archivo con su estado y que los botones se habilitan segun lo que hay.

    Los casos de VENTANA se SALTAN (SKIP, no FAIL) si el host no es STA o no hay entorno grafico.

    REGLA al tocar las ventanas (lib\form\) o GuiConvert.psm1 (la misma que en gui-tests.ps1): los
    caminos que ejercita esta
    bateria NO pueden sacar un dialogo MODAL, o la bateria se queda colgada esperando a que una
    persona pulse Aceptar y deja de servir desatendida. Por eso aqui NO se pulsa 'Iniciar' ni
    'Cancelar ahora': ademas de confirmar, lanzarian o mataran procesos de verdad.

    Uso:  powershell -ExecutionPolicy Bypass -Sta -File test\gui-convert-tests.ps1
    Sale con 0 si todo pasa (los SKIP no cuentan como fallo), 1 si algo falla.
#>
[CmdletBinding()]
param()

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
    'GuiSetup'
    'GuiConfig'
    'GuiConvert'
    'GuiJob'
    'Exec'
    'Job'
    'JobCore'
    'WorkerCore'
    'Tools'
    'MediaInfo'
    'Profile'
    'Video'
    'Audio'
    'Subtitle'
    'SubtitleSRT'
    'SetupCore'
    # Las VENTANAS, una por formulario (lib\form\); la logica que se prueba sin abrir
    # ninguna se queda en los modulos de arriba.
    'form\GuiConvertWindow'
    'form\GuiWorkerLogWindow'
    'form\GuiJobWindow'
    'form\GuiJobBulkWindow'
    'form\GuiPrepareWindow'
    'form\GuiSetupWindow'
    'form\GuiConfigChooser'
    'form\GuiToolsWindow'
    'form\GuiLogsWindow'
    'form\GuiMaintenanceWindow'
    'form\GuiCleanWindow'
    'form\GuiConfigWindow'
    'form\GuiJobProfileDialog'
    'form\GuiProfileEditorWindow'
    'form\GuiProfilesWindow'
    'form\GuiSplashWindow'
)
foreach ($m in $modules) {
    Import-Module (Join-Path $Lib ("{0}.psm1" -f $m)) -Force
}
# MODO PRUEBAS: las ventanas de la bateria salen en el monitor donde NO estas trabajando y ninguna te
# quita el primer plano (Set-CvGuiTestScreen). Antes de abrir ninguna.
# Donde, lo dice gui.testScreen del config por defecto (el monitor donde no trabajas, el del raton o
# uno fijo).
if (Initialize-CvGui) {
    $iniPant = Get-CvStartupPrefs -Root $Root
    [void](Set-CvGuiTestScreen -Mode "$($iniPant.TestScreen)" -Number ([int]$iniPant.TestScreenNumber))
}

# --- Mini-harness (mismo estilo que unit-tests.ps1 / gui-tests.ps1) ---
$script:pass = 0
$script:fail = 0
$script:skip = 0
function Assert-Eq {
    param([string]$Name, $Expected, $Actual)
    $e = if ($Expected -is [System.Array]) { ($Expected -join '|') } else { "$Expected" }
    $a = if ($Actual   -is [System.Array]) { ($Actual   -join '|') } else { "$Actual" }
    if ($e -ceq $a) {
        $script:pass++; Write-Host ("  [OK]    {0}" -f $Name) -ForegroundColor Green
    } else {
        $script:fail++; Write-Host ("  [FALLO] {0}`n           esperado: <{1}>`n           obtenido: <{2}>" -f $Name, $e, $a) -ForegroundColor Red
    }
}
function Assert-True { param([string]$Name, $Cond) Assert-Eq $Name $true ([bool]$Cond) }
function Write-Skip  { param([string]$Name, [string]$Why) $script:skip++; Write-Host ("  [SKIP]  {0}  ({1})" -f $Name, $Why) -ForegroundColor Yellow }

# ================================================================================================
# ROOT temporal con una cola sembrada a mano (no se toca nada del proyecto real).
$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("cv_cola_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null
$tmpCfg = Join-Path $tmpRoot 'config.json'
# gui.confirmCloseWithWorkers=false a proposito: la cola sembrada tiene un worker VIVO (este mismo
# proceso), y con la pregunta activada cerrar la ventana sacaria un dialogo MODAL que dejaria la
# bateria colgada para siempre. El aviso de cierre se prueba en su propio caso, mas abajo.
# previewCropOnAsk apagado: el editor de pruebas no puede abrir un ffplay que nadie va a cerrar.
Set-Content -Path $tmpCfg -Value '{ "behavior": { "workers": 2 }, "gui": { "confirmCloseWithWorkers": false, "previewCropOnAsk": false } }' -Encoding UTF8
$ctx = New-CvContext -Root $tmpRoot -ConfigPath $tmpCfg

# PID que seguro NO existe: sirve para fabricar un bloqueo/estado CADUCADO (worker muerto).
$deadPid = 0
for ($i = 999999; $i -gt 100000; $i -= 7777) {
    if ($null -eq (Get-Process -Id $i -ErrorAction SilentlyContinue)) { $deadPid = $i; break }
}

function New-FakeVideo {
    param([string]$Name, [int]$Kb = 64)
    $p = Join-Path $ctx.Original ("{0}.mkv" -f $Name)
    $bytes = New-Object byte[] ($Kb * 1024)
    [System.IO.File]::WriteAllBytes($p, $bytes)
    return $p
}
function Connect-Tools {
    <#
        Enlaza tools\ del proyecto dentro del root temporal para los casos que necesitan ffmpeg o
        ffprobe de verdad. Devuelve $true si quedo enlazado.

        Dos cuidados: el contexto ya CREA un tools\ vacio al montar el root (asi que hay que quitarlo
        antes o el enlace no se crea), y un enlace NO se borra con Remove-Item -Recurse -Force: sobre
        un punto de reparse eso puede llevarse por delante el contenido de DESTINO, es decir, las
        herramientas del repositorio. Los enlaces se quitan con 'rmdir', que solo borra el enlace.
    #>
    param([string]$Dir, [string]$Target)
    try {
        if (Test-Path -LiteralPath $Dir) {
            $it = Get-Item -LiteralPath $Dir -Force
            if ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                & cmd.exe /c rmdir "$Dir" | Out-Null
            } else {
                Remove-Item -Recurse -Force -LiteralPath $Dir -ErrorAction Stop
            }
        }
        if (Test-Path -LiteralPath $Dir) { return $false }
        New-Item -ItemType Junction -Path $Dir -Target $Target -ErrorAction Stop | Out-Null
        return $true
    } catch { return $false }
}

# Un lock VIVO es el que su dueno tiene ABIERTO (como Enter-Lock): con el PID de este proceso se deja
# abierto (compartiendo el borrado, para que el test pueda quitarlo); con uno muerto, cerrado.
$script:fakeLocks = @{}
function New-FakeLock {
    param([string]$Name, [int]$OwnerPid)
    $p = Join-Path $ctx.Proceso ("{0}.lock" -f $Name)
    if ($script:fakeLocks.ContainsKey($p)) { $script:fakeLocks[$p].Dispose(); $script:fakeLocks.Remove($p) }
    if ($OwnerPid -ne $PID) {
        Set-Content -Path $p -Value ("PID={0};HOST={1}" -f $OwnerPid, $env:COMPUTERNAME) -Encoding UTF8
        return
    }
    $fs = [System.IO.File]::Open($p, 'Create', 'ReadWrite', ([System.IO.FileShare]::Read -bor [System.IO.FileShare]::Delete))
    $b = [System.Text.Encoding]::UTF8.GetBytes(("PID={0};HOST={1}" -f $OwnerPid, $env:COMPUTERNAME))
    $fs.Write($b, 0, $b.Length); $fs.Flush()
    $script:fakeLocks[$p] = $fs
}

try {

# Cinco archivos, uno por estado posible.
[void](New-FakeVideo -Name 'Serie_1x01' -Kb 2048)   # hecho (hay salida)
[void](New-FakeVideo -Name 'Serie_1x02' -Kb 2048)   # codificando (bloqueo de un worker vivo)
[void](New-FakeVideo -Name 'Serie_1x03' -Kb 1024)   # en cola (job, sin bloqueo)
[void](New-FakeVideo -Name 'Serie_1x04' -Kb 1024)   # sin preparar (sin job)
[void](New-FakeVideo -Name 'Serie_1x05' -Kb 1024)   # bloqueo huerfano (worker muerto)

Set-Content -Path (Join-Path $ctx.Convertido ("Serie_1x01_fix.{0}" -f $ctx.OutExt)) -Value 'salida' -Encoding UTF8
foreach ($n in @('Serie_1x02', 'Serie_1x03', 'Serie_1x05')) {
    Set-Content -Path (Join-Path $ctx.Proceso ("{0}.job.json" -f $n)) -Value '{}' -Encoding UTF8
}
New-FakeLock -Name 'Serie_1x02' -OwnerPid $PID        # este proceso hace de worker vivo
New-FakeLock -Name 'Serie_1x05' -OwnerPid $deadPid    # worker que ya no existe

# ================================================================================================
Write-Host "`nWorkerCore - estado que publica un worker" -ForegroundColor Cyan
Start-CvWorkerState -Context $ctx -Role 'worker' -LogPath (Join-Path $ctx.Logs 'Convert_20260919_000000_1.log')
Assert-True 'Estado: se crea el fichero' (Test-Path -LiteralPath (Get-CvWorkerStatePath -Context $ctx))
$w0 = @(Get-CvWorkerStates -Context $ctx)
Assert-Eq   'Estado: un worker'      1         $w0.Count
Assert-Eq   'Estado: mi PID'         $PID      $w0[0].Pid
Assert-True 'Estado: vivo'           $w0[0].Alive
Assert-Eq   'Estado: arranca ocioso' 'idle'    $w0[0].Status

Set-CvWorkerFile -Context $ctx -File 'Serie_1x02'
$w1 = @(Get-CvWorkerStates -Context $ctx)
Assert-Eq   'Estado: archivo reclamado' 'Serie_1x02' $w1[0].File
Assert-Eq   'Estado: pasa a working'    'working'    $w1[0].Status
Assert-Eq   'Estado: sin progreso aun'  -1           $w1[0].Percent

Update-CvWorkerProgress -Context $ctx -Step 'Video' -Percent 42 -Eta '03:12' -Speed '1.8x'
$w2 = @(Get-CvWorkerStates -Context $ctx)
Assert-Eq 'Progreso: paso'      'Video' $w2[0].Step
Assert-Eq 'Progreso: por ciento' 42     $w2[0].Percent
Assert-Eq 'Progreso: ETA'       '03:12' $w2[0].Eta
Assert-Eq 'Progreso: velocidad' '1.8x'  $w2[0].Speed

# ================================================================================================
Write-Host "`nWorkerCore - la cola entera" -ForegroundColor Cyan
$rows = @(Get-CvQueueStatus -Context $ctx)
Assert-Eq 'Cola: una fila por video' 5 $rows.Count
function Get-Row { param([string]$Name) $rows | Where-Object { $_.Name -eq $Name } | Select-Object -First 1 }
# Posicion de una columna de la cola por su CLAVE (Get-CvQueueColumns), nunca por un numero: anadir
# una columna delante (la de 'Calidad') descuadraba todos los indices fijos de esta bateria.
function Get-QCol { param([string]$Key) Get-CvGuiCatalogIndex -Items (Get-CvQueueColumns) -Key $Key }
Assert-Eq 'Fila hecho'        'done'    (Get-Row 'Serie_1x01').State
Assert-Eq 'Fila codificando'  'working' (Get-Row 'Serie_1x02').State
Assert-Eq 'Fila en cola'      'queued'  (Get-Row 'Serie_1x03').State
Assert-Eq 'Fila sin preparar' 'pending' (Get-Row 'Serie_1x04').State
Assert-Eq 'Fila huerfana'     'stale'   (Get-Row 'Serie_1x05').State
Assert-True 'Fila hecho: tamano de salida' ((Get-Row 'Serie_1x01').OutSizeKb -ge 0)
Assert-Eq   'Fila hecho: 100%'             ((Get-Row 'Serie_1x01').Percent -eq 100) $true
# Si la salida se quedo con el video ORIGINAL (recodificar la engordaba), la fila lo dice: es lo
# unico que no se ve mirando el tamano, y el job ya no existe para contarlo.
$kvFila = [pscustomobject]@{
    Name = 'Serie_1x01'
    State = 'done'
    StateText = 'Hecho'
    SizeKb = 2048
    OutSizeKb = 2000
    HasJob = $false
    BorderGuess = ''
    VideoGuess = 'original'
}
Assert-True 'Fila hecho: dice que el video es el original' ((@(Format-CvQueueRow -Row $kvFila)[(Get-QCol 'prog')]).Contains((Get-CvText -Key 'cola.videooriginal').Trim()))
$kvFila.VideoGuess = ''
# OJO: -match no distingue mayusculas, y la celda ya dice '% del original'; se busca la marca entera.
Assert-Eq   'Fila hecho: sin marca no dice nada' $false ((@(Format-CvQueueRow -Row $kvFila)[(Get-QCol 'prog')]) -match '\[video ORIGINAL\]')
# La fila que esta en curso trae el progreso del worker que la publica (no hay que buscarlo aparte).
$r02 = Get-Row 'Serie_1x02'
Assert-Eq 'Fila en curso: worker'   $PID    $r02.WorkerPid
Assert-Eq 'Fila en curso: paso'     'Video' $r02.Step
Assert-Eq 'Fila en curso: por ciento' 42    $r02.Percent
Assert-Eq 'Fila en curso: ETA'      '03:12' $r02.Eta
Assert-True 'Fila huerfana: marcada como caducada' (Get-Row 'Serie_1x05').Stale
Assert-Eq   'Fila sin preparar: sin job' $false (Get-Row 'Serie_1x04').HasJob

$tot = Get-CvQueueTotals -Rows $rows
Assert-Eq 'Totales: total'  5 $tot.Total
Assert-Eq 'Totales: hecho'  1 $tot.Done
Assert-Eq 'Totales: curso'  1 $tot.Working
Assert-Eq 'Totales: cola'   1 $tot.Queued
Assert-Eq 'Totales: sin preparar' 1 $tot.Pending
Assert-Eq 'Totales: huerfano' 1 $tot.Stale

# REGRESION: el fichero de salida EXISTE mientras se escribe (la ruta de una sola pasada escribe
# directamente en Convertido\), asi que mirar solo la salida marcaba 'Hecho' a los pocos segundos de
# empezar, con el worker todavia codificando. Mientras haya quien lo trabaje, manda eso.
$outMedias = Join-Path $ctx.Convertido ("Serie_1x02_fix.{0}" -f $ctx.OutExt)
Set-Content -Path $outMedias -Value 'a medio escribir' -Encoding UTF8
$rMid = @(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x02' }
Assert-Eq 'Salida a medio escribir: sigue codificando' 'working' $rMid.State
Remove-Item -Force -LiteralPath $outMedias
# Y en cuanto nadie lo trabaja (sin bloqueo ni worker), la salida manda: hecho.
Remove-Item -Force -LiteralPath (Join-Path $ctx.Proceso 'Serie_1x03.job.json')
Set-Content -Path (Join-Path $ctx.Convertido ("Serie_1x03_fix.{0}" -f $ctx.OutExt)) -Value 'salida' -Encoding UTF8
Assert-Eq 'Sin nadie trabajando: hecho' 'done' (@(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x03' }).State
Remove-Item -Force -LiteralPath (Join-Path $ctx.Convertido ("Serie_1x03_fix.{0}" -f $ctx.OutExt))
Set-Content -Path (Join-Path $ctx.Proceso 'Serie_1x03.job.json') -Value '{}' -Encoding UTF8

# CANCELADO a medias: queda la salida A MEDIAS y el job SIN borrar (el worker solo lo borra al acabar
# bien). Eso no es 'hecho': ademas bloquea el reintento, porque el worker salta lo que ya tiene salida.
$outMedio = Join-Path $ctx.Convertido ("Serie_1x03_fix.{0}" -f $ctx.OutExt)
Set-Content -Path $outMedio -Value 'a medias' -Encoding UTF8
$rPar = @(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x03' }
Assert-Eq   'Cancelado: sale como sin terminar' 'partial' $rPar.State
Assert-Eq   'Cancelado: no dice Hecho'          'Sin terminar' $rPar.StateText
Assert-True 'Cancelado: la fila lo explica'     ((@(Format-CvQueueRow -Row $rPar)[(Get-QCol 'prog')]) -match 'a medias')
$bulkPar = Get-CvQueueBulkActions -Rows @($rPar)
Assert-Eq   'Cancelado: se puede purgar'        1 @($bulkPar.Purge).Count
Assert-Eq   'Cancelado: texto de purgar'        'Eliminar la salida a medias (se rehace)' $bulkPar.PurgeText
Assert-Eq   'Cancelado: purgadas'               1 (Remove-CvQueueOutput -Context $ctx -Names @('Serie_1x03'))

# ...y desde que las salidas se escriben en su .part (Get-CvPartialPath), una codificacion CORTADA ya
# no deja nada con el nombre final: lo que queda es el .part, que no cuenta como salida. El archivo
# vuelve a 'en cola' y el worker lo rehace solo, sin que haya que purgar nada a mano.
$outFinal = Get-OutputPath $ctx 'Serie_1x03'
$outPart  = Get-CvPartialPath -Path $outFinal
Set-Content -Path $outPart -Value 'cortado a medias' -Encoding UTF8
$rCut = @(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x03' }
Assert-Eq   'Cortado (.part): vuelve a la cola'   'queued' $rCut.State
Assert-Eq   'Cortado (.part): sin salida final'   $false (Test-Path -LiteralPath $outFinal)
Remove-Item -Force -LiteralPath $outPart
# La salida se busca por su nombre EXACTO: una 'x_fix.mp4' de cuando la salida era mp4 (o cualquier
# 'x_fix.<otra cosa>') no es la 'x_fix.mkv' que espera el worker, y la cola no puede decir 'hecho'.
$outOtra = Join-Path $ctx.Convertido 'Serie_1x03_fix.mp4'
if ("$($ctx.OutExt)" -ne 'mp4') {
    Set-Content -Path $outOtra -Value 'otra extension' -Encoding UTF8
    $rOtra = @(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x03' }
    Assert-Eq 'Otra extension: no es la salida' 'queued' $rOtra.State
    Remove-Item -Force -LiteralPath $outOtra
}
Assert-True 'Cancelado: la salida ya no esta'   (-not (Test-Path -LiteralPath $outMedio))
Assert-Eq   'Cancelado: vuelve a la cola'       'queued' (@(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x03' }).State
# Y lo ya HECHO (salida sin job) no se ofrece purgar: ahi no hay nada roto.
Assert-Eq   'Hecho: no se ofrece purgar' 0 @((Get-CvQueueBulkActions -Rows @(@(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x01' })).Purge).Count

# Un worker MUERTO que dejo su estado no cuenta como vivo ni se queda con el archivo.
$ghost = Join-Path $ctx.Proceso ("{0}.worker.json" -f $deadPid)
Set-Content -Path $ghost -Value (('{{ "pid": {0}, "host": "{1}", "status": "working", "file": "Serie_1x03", "percent": 10 }}' -f $deadPid, $env:COMPUTERNAME)) -Encoding UTF8
$wAll = @(Get-CvWorkerStates -Context $ctx)
Assert-Eq   'Fantasma: dos estados'   2 $wAll.Count
Assert-Eq   'Fantasma: no esta vivo'  1 @($wAll | Where-Object { -not $_.Alive }).Count
Assert-Eq   'Fantasma: no se apunta el archivo' 'queued' (@(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -eq 'Serie_1x03' }).State
Assert-Eq   'Fantasma: se puede limpiar' 1 (Remove-CvWorkerStates -States @($wAll | Where-Object { -not $_.Alive }))
Assert-True 'Fantasma: ya no esta'    (-not (Test-Path -LiteralPath $ghost))

# ================================================================================================
Write-Host "`nWorkerCore - parada ordenada y comprobacion previa" -ForegroundColor Cyan
Assert-Eq   'Parada: al principio no hay' $false (Test-CvWorkerStop -Context $ctx)
Assert-True 'Parada: se pide'             (Set-CvWorkerStop -Context $ctx)
Assert-True 'Parada: se ve'               (Test-CvWorkerStop -Context $ctx)
Clear-CvWorkerStop -Context $ctx
Assert-Eq   'Parada: se retira'           $false (Test-CvWorkerStop -Context $ctx)
# La bandera vive en Proceso\ y es de los bloqueos (patrones de Job.psm1)... pero mientras haya un
# archivo EN CURSO (aqui, el lock vivo sembrado de Serie_1x02) la limpieza no se la lleva: los workers
# la miran entre archivo y archivo, y quitarla tras pulsar Parar hacia que siguieran.
[void](Set-CvWorkerStop -Context $ctx)
Assert-True 'Parada: es de los bloqueos'     ((Get-CvProcesoPatterns -What locks) -contains 'stop.flag')
Assert-True 'Parada: con trabajo en curso, la limpieza no la quita' (-not (@(Get-CvSetupCleanTargets -Context $ctx -What locks | ForEach-Object { $_.Name }) -contains 'stop.flag'))
Clear-CvWorkerStop -Context $ctx

# Sin ffmpeg instalado en el root temporal NO se puede trabajar: se avisa con el motivo (y con las
# versiones que SI hay) en vez de dejar que reviente el primer Process.Start. Lo comprueban tanto el
# arranque de la ventana como el de los workers y el de PREPARAR.
$ready = Test-CvConvertReady -Context $ctx
Assert-Eq   'Listo: no, falta ffmpeg' $false $ready.Ok
Assert-True 'Listo: dice por que'     ($ready.Reason -match 'ffmpeg')
Assert-True 'Listo: dice que hacer'   ($ready.Reason -match 'setup')
Assert-True 'Listo: trae lista de avisos' ($null -ne $ready.Warnings)
# Las herramientas OPCIONALES solo se avisan si esta configuracion las va a usar: con el metodo de
# volumen por defecto (loudnorm) no se dice nada de aacgain.
$ctxAac = New-CvContext -Root $tmpRoot -ConfigPath $tmpCfg
Assert-Eq   'Listo: sin aacgain configurado, sin aviso' 0 @(@((Test-CvConvertReady -Context $ctxAac).Warnings) | Where-Object { $_ -match 'aacgain' }).Count

# ================================================================================================
Write-Host "`nGuiConvert - formato de las filas (sin ventana)" -ForegroundColor Cyan

$cells = @(Format-CvQueueRow -Row (Get-Row 'Serie_1x02'))
Assert-Eq   'Celdas: una por columna' (Get-CvQueueColumns).Count $cells.Count
Assert-Eq   'Celdas: nombre'          'Serie_1x02' $cells[(Get-QCol 'file')]
Assert-Eq   'Celdas: estado'          'Codificando' $cells[(Get-QCol 'state')]
Assert-Eq   'Celdas: worker'          ("#{0}" -f $PID) $cells[(Get-QCol 'worker')]
Assert-True 'Celdas: progreso lleva el paso' ($cells[(Get-QCol 'prog')] -match 'Video')
Assert-True 'Celdas: progreso lleva el %'    ($cells[(Get-QCol 'prog')] -match '42%')
Assert-True 'Celdas: progreso lleva la velocidad' ($cells[(Get-QCol 'prog')] -match '1.8x')
Assert-Eq   'Celdas: ETA'             '03:12' $cells[(Get-QCol 'eta')]
# La barra es la MISMA que pinta la consola (Get-CvProgressBar): si cambia alli, cambia aqui.
$bar = Get-CvProgressBar -Percent 42 -Width 12
Assert-True 'Celdas: barra como en consola' ($cells[(Get-QCol 'prog')].Contains($bar))

$cellsDone = @(Format-CvQueueRow -Row (Get-Row 'Serie_1x01'))
Assert-Eq   'Celdas hecho: estado'    'Hecho' $cellsDone[(Get-QCol 'state')]
Assert-Eq   'Celdas hecho: sin worker' ''     $cellsDone[(Get-QCol 'worker')]
$cellsStale = @(Format-CvQueueRow -Row (Get-Row 'Serie_1x05'))
Assert-Eq   'Celdas huerfana: estado' (Get-CvText -Key 'cola.est.stale') $cellsStale[(Get-QCol 'state')]
Assert-True 'Celdas huerfana: lo explica' ($cellsStale[(Get-QCol 'prog')] -match 'ya no existe')
# La barra va entre corchetes para que se vea la escala (el tramo vacio casi no pinta a 9pt).
Assert-True 'Celdas: barra delimitada' ($cells[(Get-QCol 'prog')] -match '\[')
$cellsPend = @(Format-CvQueueRow -Row (Get-Row 'Serie_1x04'))
Assert-True 'Celdas sin preparar: lo explica' ($cellsPend[(Get-QCol 'prog')] -match 'PREPARAR')
# Las columnas nuevas: de un vistazo, que archivos llevan recorte y cuales tienen algo de audio que
# revisar. Salen del JOB (sin ffprobe), asi que un archivo sin job las deja vacias.
$rowB = [pscustomobject]@{
    Name = 'x'; SizeKb = 0; StateText = 'En cola'; State = 'queued'; WorkerPid = 0
    Percent = -1; Step = ''; Eta = ''; Speed = ''; OutSizeKb = 0
    Crop = '1920:960:0:60'; Detect = $true; AudioSkip = $false
    AudioTracks = @([pscustomobject]@{ Index = 1; Lang = 'spa'; Sync = -0.25; Is51 = $true; Default = $true })
}
$rowB | Add-Member -NotePropertyName HasJob -NotePropertyValue $true
$cellsB = @(Format-CvQueueRow -Row $rowB)
Assert-Eq   'Celdas: bordes marcados'  '[x]' $cellsB[(Get-QCol 'borders')]
Assert-True 'Celdas: audio con sync'   ($cellsB[(Get-QCol 'audio')] -match 'sync -0')
Assert-True 'Celdas: audio dice 5.1'   ($cellsB[(Get-QCol 'audio')] -match '5\.1')
$rowN = [pscustomobject]@{
    Name = 'x'; SizeKb = 0; StateText = 'En cola'; State = 'queued'; WorkerPid = 0
    Percent = -1; Step = ''; Eta = ''; Speed = ''; OutSizeKb = 0
    Crop = ''; Detect = $true; AudioSkip = $false
    AudioTracks = @([pscustomobject]@{ Index = 1; Lang = 'spa'; Sync = 0; Is51 = $false; Default = $true })
}
$rowN | Add-Member -NotePropertyName HasJob -NotePropertyValue $true
$cellsN = @(Format-CvQueueRow -Row $rowN)
Assert-Eq   'Celdas: se busco y no hay barras' '[ ]' $cellsN[(Get-QCol 'borders')]
Assert-Eq   'Celdas: audio sin nada que decir' ''    $cellsN[(Get-QCol 'audio')]
# Sin job no se sabe nada: las dos columnas en blanco (ni '[ ]' ni 'sin audio', que serian mentira).
$rowSin = [pscustomobject]@{
    Name = 'x'; SizeKb = 0; StateText = 'Sin preparar'; State = 'pending'; WorkerPid = 0
    Percent = -1; Step = ''; Eta = ''; Speed = ''; OutSizeKb = 0; HasJob = $false
    Crop = ''; Detect = $false; AudioSkip = $false; AudioTracks = @()
}
$cellsSin = @(Format-CvQueueRow -Row $rowSin)
Assert-Eq   'Celdas sin job: bordes en blanco' '' $cellsSin[(Get-QCol 'borders')]
Assert-Eq   'Celdas sin job: audio en blanco'  '' $cellsSin[(Get-QCol 'audio')]

# Acciones EN BLOQUE sobre varias filas marcadas (la lista es de seleccion multiple).
# REGRESION: los jobs sembrados aqui son '{}' (sin perfil ni secciones), que es lo que puede haber
# con un job de una version anterior o a medio escribir. El resumen tiene que SALIR igual: si lanza
# una excepcion, y la pinta un manejador de WinForms, no es un error -es un cuelgue de la aplicacion.
$sumRoto = @(Get-CvJobSummaryLines -Context $ctx -Name 'Serie_1x03')
Assert-True 'Resumen job incompleto: no revienta' ($sumRoto.Count -ge 3)
Assert-True 'Resumen job incompleto: lo dice'     ((($sumRoto -join ' ') -match 'no trae perfil'))
Assert-True 'Resumen job incompleto: sigue con lo demas' ((($sumRoto -join ' ') -match 'SALIDA'))

$bulkAll = Get-CvQueueBulkActions -Rows $rows
# Codificar solo los elegidos: solo cuentan los que estan EN COLA (lo demas no se puede lanzar).
Assert-Eq   'Bloque: a codificar'         1 @($bulkAll.Start).Count
Assert-Eq   'Bloque: texto de codificar'  'Codificar solo este' $bulkAll.StartText
Assert-Eq   'Bloque: nada que codificar si no hay cola' 0 @((Get-CvQueueBulkActions -Rows @($rows | Where-Object { $_.State -ne 'queued' })).Start).Count
Assert-Eq   'Bloque: bloqueos a liberar'  1 @($bulkAll.Free).Count
Assert-Eq   'Bloque: jobs a quitar'       2 @($bulkAll.Drop).Count      # el 'en cola' y el huerfano
Assert-True 'Bloque: no toca el que se codifica' (@($bulkAll.Drop | Where-Object { $_.State -eq 'working' }).Count -eq 0)
Assert-True 'Bloque: ni el ya hecho'      (@($bulkAll.Drop | Where-Object { $_.State -eq 'done' }).Count -eq 0)
Assert-Eq   'Bloque: texto en plural'     'Quitar de la cola los 2 seleccionados (borrar sus jobs)' $bulkAll.DropText
# Cortar SOLO lo elegido: se ofrece para las filas que se estan codificando AHORA (y mata su
# worker, no todos). En la cola sembrada hay exactamente una.
Assert-Eq   'Bloque: se puede cortar una'  1 @($bulkAll.Kill).Count
Assert-Eq   'Bloque: la que se codifica'   'Serie_1x02' @($bulkAll.Kill)[0].Name
Assert-Eq   'Bloque: texto de cortar'      (Get-CvText -Key 'cola.acc.kill.1') $bulkAll.KillText
Assert-Eq   'Bloque: nada que cortar sin workers' 0 @((Get-CvQueueBulkActions -Rows @($rows | Where-Object { $_.State -ne 'working' })).Kill).Count
$bulkUno = Get-CvQueueBulkActions -Rows @($rows | Where-Object { $_.State -eq 'queued' })
Assert-Eq   'Bloque: texto en singular'   'Quitar de la cola (borrar su job)' $bulkUno.DropText
Assert-Eq   'Bloque: singular al liberar' (Get-CvText -Key 'cola.acc.free.1') $bulkUno.FreeText
$bulkNada = Get-CvQueueBulkActions -Rows @()
Assert-Eq   'Bloque: sin seleccion, nada' 0 (@($bulkNada.Free).Count + @($bulkNada.Drop).Count)
$bulkPend = Get-CvQueueBulkActions -Rows @($rows | Where-Object { $_.State -eq 'pending' })
Assert-Eq   'Bloque: sin preparar no tiene job que quitar' 0 @($bulkPend.Drop).Count

# Ancho de la columna de progreso: se queda con lo que sobra a la derecha, con un minimo (es la que
# mas informacion lleva: paso, barra, % y velocidad).
# Un listado de Original\ que sale VACIO no puede vaciar la ventana si la carpeta sigue con
# ficheros: Get-CvFiles se traga los errores del disco, y eso dejaba la tabla EN BLANCO.
Assert-Eq   'Listado vacio: con ficheros dentro se conserva' $true  (Test-CvQueueKeepRows -Rows 0 -Items 23 -DirExists $true -RealFiles 23)
Assert-Eq   'Listado vacio: carpeta vacia de verdad, se vacia' $false (Test-CvQueueKeepRows -Rows 0 -Items 23 -DirExists $true -RealFiles 0)
Assert-Eq   'Listado vacio: carpeta que ya no esta, se vacia' $false (Test-CvQueueKeepRows -Rows 0 -Items 23 -DirExists $false -RealFiles 0)
Assert-Eq   'Listado vacio: si la lista ya estaba vacia, nada' $false (Test-CvQueueKeepRows -Rows 0 -Items 0 -DirExists $true -RealFiles 5)
Assert-Eq   'Listado con filas: no aplica'                  $false (Test-CvQueueKeepRows -Rows 23 -Items 23 -DirExists $true -RealFiles 23)

# Y con QUE se cuenta: la misma regla del listado, no "cuantos ficheros hay". Contando cualquier
# cosa, un .srt al lado de los videos hacia creer que el listado mentia y la ultima fila no se
# borraba nunca: el archivo ya no estaba y su fila seguia en la lista (medido en la ventana).
$exts = @('*.mkv', '*.mp4')
Assert-Eq 'Recuento: cuenta los videos'            2 (Get-CvQueueRealCount -Paths @('D:\o\a.mkv', 'D:\o\b.mp4') -Filters $exts)
Assert-Eq 'Recuento: un .srt al lado no cuenta'    1 (Get-CvQueueRealCount -Paths @('D:\o\a.mkv', 'D:\o\a.srt') -Filters $exts)
Assert-Eq 'Recuento: solo restos = carpeta vacia'  0 (Get-CvQueueRealCount -Paths @('D:\o\a.srt', 'D:\o\Thumbs.db') -Filters $exts)
Assert-Eq 'Recuento: sin nada, cero'               0 (Get-CvQueueRealCount -Paths @() -Filters $exts)
# La trampa 8.3 de Windows ('*.mp4' casa '.mp4v' con -Filter): aqui se compara con -like, que no.
Assert-Eq 'Recuento: .mp4v no es .mp4'             0 (Get-CvQueueRealCount -Paths @('D:\o\a.mp4v') -Filters $exts)
# Y el caso entero, que es el que se veia: borrado el ultimo video, queda un .srt -> la lista se vacia.
Assert-Eq 'Recuento: lo que queda no son videos'   0 (Get-CvQueueRealCount -Paths @('D:\o\Serie_1x01.srt') -Filters $exts)
Assert-True 'Vaciar: con un .srt suelto, la lista SI se vacia' `
    (-not (Test-CvQueueKeepRows -Rows 0 -Items 1 -DirExists $true -RealFiles (Get-CvQueueRealCount -Paths @('D:\o\Serie_1x01.srt') -Filters $exts)))
Assert-Eq   'Progreso: ocupa lo que sobra'       400 (Get-CvQueueProgressWidth -ClientWidth 1100 -OtherWidths 700)
Assert-Eq   'Progreso: ventana estrecha -> minimo' 220 (Get-CvQueueProgressWidth -ClientWidth 800 -OtherWidths 700)
Assert-Eq   'Progreso: minimo a medida'          300 (Get-CvQueueProgressWidth -ClientWidth 400 -OtherWidths 700 -Min 300)
Assert-True 'Progreso: nunca negativo'           ((Get-CvQueueProgressWidth -ClientWidth 0 -OtherWidths 700) -gt 0)

# El temporizador: con workers, el ritmo del progreso; ARRANCANDO (recien pulsado Iniciar, ningun
# worker ha publicado todavia) tambien, porque si no se paraba justo en ese hueco y la fila no
# pasaba a 'Codificando' hasta pulsar Actualizar a mano; y parado, lo que diga la config.
$tkVivos = Get-CvQueueTickPlan -Live 2 -RefreshMs 1000 -IdleMs 0
Assert-True 'Ritmo: con workers, en marcha'      ([bool]$tkVivos.Enabled)
Assert-Eq   'Ritmo: con workers, el del progreso' 1000 ([int]$tkVivos.Interval)
$tkArr = Get-CvQueueTickPlan -Live 0 -Starting $true -RefreshMs 1000 -IdleMs 0
Assert-True 'Ritmo: arrancando, sigue mirando'   ([bool]$tkArr.Enabled)
Assert-Eq   'Ritmo: arrancando, mismo ritmo'     1000 ([int]$tkArr.Interval)
$tkPara = Get-CvQueueTickPlan -Live 0 -RefreshMs 1000 -IdleMs 0
Assert-Eq   'Ritmo: parada y sin latido, se para' $false ([bool]$tkPara.Enabled)
$tkIdle = Get-CvQueueTickPlan -Live 0 -RefreshMs 1000 -IdleMs 10000
Assert-True 'Ritmo: con latido configurado, sigue' ([bool]$tkIdle.Enabled)
Assert-Eq   'Ritmo: y al ritmo del latido'       10000 ([int]$tkIdle.Interval)
# Quedan archivos por sondear (calidad, bordes): sigue pasando aunque la config diga 'parado', o la
# columna se quedaba a medias hasta pulsar Actualizar.
$tkSonda = Get-CvQueueTickPlan -Live 0 -RefreshMs 1000 -IdleMs 0 -Probing $true
Assert-True 'Ritmo: sondeando, sigue mirando'     ([bool]$tkSonda.Enabled)
Assert-Eq   'Ritmo: sondeando, al ritmo del progreso' 1000 ([int]$tkSonda.Interval)

# ================================================================================================
Write-Host "`nGuiConvert - columna Calidad" -ForegroundColor Cyan
Assert-Eq   'Calidad: la columna existe'          9 (Get-CvQueueColumns).Count
Assert-Eq   'Calidad: va detras del tamano'       ((Get-QCol 'size') + 1) (Get-QCol 'quality')
Assert-Eq   'Calidad: misma calidad, una sola'    '1080p' (Format-CvQueueQualityCell -Source '1080p' -Output '1080p')
# Un job viejo que AMPLIA aunque su perfil diga 'solo reducir' se marca en la celda.
Assert-Eq   'Cola: la celda lo marca'                    (Get-CvText -Key 'cola.calidad.amplia' -Values @((Get-CvText -Key 'cola.calidad.par' -Values @('1080p', '1440p')))) (Format-CvQueueQualityCell -Source '1080p' -Output '1440p' -Enlarges $true)
Assert-Eq   'Cola: sin ampliar, como siempre'            (Get-CvText -Key 'cola.calidad.par' -Values @('4K', '1080p')) (Format-CvQueueQualityCell -Source '4K' -Output '1080p')
Assert-Eq   'Calidad: sin la de salida, una sola' '1080p' (Format-CvQueueQualityCell -Source '1080p')
Assert-Eq   'Calidad: si se reescala, las dos'    ('1080p {0} 720p' -f [char]0x2192) (Format-CvQueueQualityCell -Source '1080p' -Output '720p')
Assert-Eq   'Calidad: sin saberla, en blanco'     '' (Format-CvQueueQualityCell -Source '' -Output '720p')
$rowQ = [pscustomobject]@{
    Name = 'x'; SizeKb = 0; StateText = 'En cola'; State = 'queued'; WorkerPid = 0
    Percent = -1; Step = ''; Eta = ''; Speed = ''; OutSizeKb = 0; HasJob = $true
    Crop = ''; Detect = $false; AudioSkip = $false; AudioTracks = @()
    Quality = '4K'; QualityOut = '1080p'
}
Assert-Eq   'Calidad: en su columna de la fila'   ('4K {0} 1080p' -f [char]0x2192) (@(Format-CvQueueRow -Row $rowQ)[(Get-QCol 'quality')])

# Del JOB, sin ffprobe: el tamano del original va dentro y la salida se calcula con su reescalado.
[void](New-FakeVideo -Name 'Serie_9x01' -Kb 64)
Set-Content -Path (Join-Path $ctx.Proceso 'Serie_9x01.job.json') -Encoding UTF8 -Value (
    '{ "video": { "skip": false, "crop": "1920:800:0:140", "resize": "1280:-2", "width": 1920, "height": 1080, "sar": "1:1" }, "audio": { "skip": true } }')
$rowsQ = @(Get-CvQueueStatus -Context $ctx)
$q9 = @($rowsQ | Where-Object { $_.Name -eq 'Serie_9x01' })[0]
Assert-Eq   'Calidad: del job, la del original'   '1080p' "$($q9.Quality)"
Assert-Eq   'Calidad: del job, la de la salida'   '720p'  "$($q9.QualityOut)"
Assert-Eq   'Calidad: del job no hay que sondear' $false ([bool]$q9.Probing)
# Sin job (y sin presupuesto para mirar el original) se queda esperando su sonda.
$q4 = @($rowsQ | Where-Object { $_.Name -eq 'Serie_1x04' })[0]
Assert-Eq   'Calidad: sin job, todavia no se sabe' '' "$($q4.Quality)"
Assert-Eq   'Calidad: sin job, pendiente de sonda' $true ([bool]$q4.Probing)
Remove-Item -LiteralPath (Join-Path $ctx.Proceso 'Serie_9x01.job.json') -Force
Remove-Item -LiteralPath (Join-Path $ctx.Original 'Serie_9x01.mkv') -Force

# ================================================================================================
Write-Host "`nGuiConvert - avance de la tanda, icono y barra de tareas" -ForegroundColor Cyan
$tRows = @(
    [pscustomobject]@{ Name = 'a'; State = 'done';    Percent = 100 }
    [pscustomobject]@{ Name = 'b'; State = 'working'; Percent = 50 }
    [pscustomobject]@{ Name = 'c'; State = 'queued';  Percent = -1 }
    [pscustomobject]@{ Name = 'd'; State = 'pending'; Percent = -1 }
    [pscustomobject]@{ Name = 'e'; State = 'done';    Percent = 100 }
)
# La tanda: sin workers se vacia; con ellos y sin tanda, lo que hay en cola y en curso.
Assert-Eq   'Tanda: sin workers, vacia'           0 @(Update-CvQueueBatch -Batch @('a', 'b') -Rows $tRows -Live 0).Count
Assert-Eq   'Tanda: arrancando se conserva'       'a|b' (@(Update-CvQueueBatch -Batch @('a', 'b') -Rows $tRows -Live 0 -Starting $true) -join '|')
Assert-Eq   'Tanda: sin tanda, cola y en curso'   'b|c' (@(Update-CvQueueBatch -Rows $tRows -Live 1) -join '|')
Assert-Eq   'Tanda: suma lo que se pone a codificar' 'c|b' (@(Update-CvQueueBatch -Batch @('c') -Rows $tRows -Live 1) -join '|')
# El avance: hecho = 100, en curso = su %, esperando = 0; los hechos ANTES de la tanda no cuentan.
$pr = Get-CvQueueProgress -Rows $tRows -Batch @('a', 'b', 'c')
Assert-Eq   'Avance: de la tanda, no de la carpeta' 50 ([int]$pr.Percent)
Assert-Eq   'Avance: hechos y total'              '1/3' ("{0}/{1}" -f $pr.Done, $pr.Total)
Assert-Eq   'Avance: un nombre que ya no esta no cuenta' 75 ([int](Get-CvQueueProgress -Rows $tRows -Batch @('a', 'b', 'zz')).Percent)
Assert-Eq   'Avance: sin tanda no se sabe'        $false ([bool](Get-CvQueueProgress -Rows $tRows).Known)

# Los fotogramas del icono: 'progress' lleva el % y su punta parpadea; 'spin' gira de 45 en 45.
$f0 = Get-CvTrayAnimFrame -Mode 'progress' -Frame 0 -Percent 40
$f1 = Get-CvTrayAnimFrame -Mode 'progress' -Frame 1 -Percent 40
Assert-Eq   'Icono: el anillo lleva el avance'    40 ([int]$f0.Progress)
Assert-True 'Icono: la punta parpadea'            ([bool]$f0.Pulse -ne [bool]$f1.Pulse)
Assert-True 'Icono: y cada fotograma es otro dibujo' ("$($f0.Key)" -ne "$($f1.Key)")
Assert-Eq   'Icono: el % se acota'                100 ([int](Get-CvTrayAnimFrame -Mode 'progress' -Percent 250).Progress)
Assert-Eq   'Icono: girando, 45 grados por fotograma' 135 ([int](Get-CvTrayAnimFrame -Mode 'spin' -Frame 3).Spin)
Assert-Eq   'Icono: y vuelta entera en 8'         0 ([int](Get-CvTrayAnimFrame -Mode 'spin' -Frame 8).Spin)
Assert-True 'Icono: el punto se enciende y se apaga' ([bool](Get-CvTrayAnimFrame -Mode 'dot' -Frame 0).Dot -and -not [bool](Get-CvTrayAnimFrame -Mode 'dot' -Frame 1).Dot)
Assert-Eq   'Icono: quieto es el de siempre'      'static' "$((Get-CvTrayAnimFrame -Mode 'off' -Frame 5).Key)"
# Cuando se mueve: escondida, con workers y con una animacion elegida.
Assert-True 'Icono: escondida y codificando, se mueve' (Test-CvTrayAnimate -Mode 'progress' -Hidden $true -Live 1)
Assert-Eq   'Icono: a la vista, quieto'           $false (Test-CvTrayAnimate -Mode 'progress' -Hidden $false -Live 1)
Assert-Eq   'Icono: sin workers, quieto'          $false (Test-CvTrayAnimate -Mode 'spin' -Hidden $true -Live 0)
Assert-Eq   'Icono: apagado, quieto'              $false (Test-CvTrayAnimate -Mode 'off' -Hidden $true -Live 1)
Assert-Eq   'Icono: modo desconocido, quieto'     $false (Test-CvTrayAnimate -Mode 'girar' -Hidden $true -Live 1)

# El boton de la barra de tareas.
$tb = Get-CvTaskbarProgressPlan -Live 1 -Progress $pr
Assert-Eq   'Barra: codificando, verde con su %'  'normal|50' ("{0}|{1}" -f $tb.State, $tb.Percent)
$tb = Get-CvTaskbarProgressPlan -Live 1 -Stopping $true -Progress $pr
Assert-Eq   'Barra: parando, amarilla'            'paused|50' ("{0}|{1}" -f $tb.State, $tb.Percent)
Assert-Eq   'Barra: arrancando, la que va y viene' 'indeterminate' "$((Get-CvTaskbarProgressPlan -Live 0 -Starting $true).State)"
Assert-Eq   'Barra: con workers sin avance, igual' 'indeterminate' "$((Get-CvTaskbarProgressPlan -Live 1).State)"
Assert-Eq   'Barra: sin nada, el boton normal'    'none' "$((Get-CvTaskbarProgressPlan -Live 0 -Progress $pr).State)"
Assert-Eq   'Barra: estados conocidos'            8 ([int](Get-CvGuiTaskbarStates).paused)

# ================================================================================================
Write-Host "`nGuiConvert - una sola cola por instalacion" -ForegroundColor Cyan
$inA = Get-CvQueueInstanceNames -Root 'D:\Programas\ConvertVideo\'
$inB = Get-CvQueueInstanceNames -Root 'd:\programas\convertvideo'
$inC = Get-CvQueueInstanceNames -Root 'E:\Otra\ConvertVideo'
Assert-Eq   'Instancia: la misma carpeta escrita de otra forma, el mismo nombre' "$($inA.Mutex)" "$($inB.Mutex)"
Assert-True 'Instancia: otra copia del programa, otro nombre' ("$($inA.Mutex)" -ne "$($inC.Mutex)")
Assert-True 'Instancia: por sesion de Windows'    ("$($inA.Mutex)".StartsWith('Local\'))
Assert-True 'Instancia: evento propio'            ("$($inA.Event)" -ne "$($inA.Mutex)")
# De verdad, con una carpeta que no usa nadie: la primera se la queda; la segunda le avisa y se va.
$raizInst = Join-Path ([System.IO.Path]::GetTempPath()) ('cv_inst_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$primera = Request-CvQueueInstance -Root $raizInst
Assert-Eq   'Instancia: la primera se la queda'   $true ([bool]$primera.First)
Assert-Eq   'Instancia: sin aviso todavia'        $false ([bool]$primera.Event.WaitOne(0))
$segunda = Request-CvQueueInstance -Root $raizInst
Assert-Eq   'Instancia: la segunda no abre otra'  $false ([bool]$segunda.First)
Assert-Eq   'Instancia: y le avisa a la primera'  $true ([bool]$primera.Event.WaitOne(0))
Assert-Eq   'Instancia: el aviso se consume'      $false ([bool]$primera.Event.WaitOne(0))
Exit-CvQueueInstance -Instance $primera
$tercera = Request-CvQueueInstance -Root $raizInst
Assert-Eq   'Instancia: cerrada la primera, la siguiente vuelve a ser primera' $true ([bool]$tercera.First)
Exit-CvQueueInstance -Instance $tercera

# ================================================================================================
Write-Host "`nPantalla de arranque (su propio hilo)" -ForegroundColor Cyan
# Sale en su PROPIO hilo: aqui se espera a que se vea sin bombear mensajes de este, que es justo lo
# que pasa al arrancar (el hilo principal esta cargando modulos y no repinta nada).
Assert-Eq   'Arranque: claro, el azul de la pastilla del icono' '10,92,176' (@((Get-CvSplashColors).Bottom) -join ',')
# En oscuro, los de la paleta oscura: esta pantalla no puede pedirsela (sale antes de cargar Gui),
# asi que se comprueba aqui que no se han separado.
$splO = Get-CvSplashColors -Dark $true
$palO = Get-CvGuiPalette -Theme 'dark'
foreach ($par in @(
    @{ S = 'Bottom'; P = 'Back' }
    @{ S = 'Text';   P = 'Fore' }
    @{ S = 'Soft';   P = 'Muted' }
    @{ S = 'Track';  P = 'Border' }
    @{ S = 'Bar';    P = 'Accent' }
    @{ S = 'Edge';   P = 'Border' }
)) {
    $cp = $palO[$par.P]
    Assert-Eq ("Arranque oscuro: {0} = {1} de la paleta" -f $par.S, $par.P) ("{0},{1},{2}" -f $cp.R, $cp.G, $cp.B) (@($splO[$par.S]) -join ',')
}
# En la barra de tareas, solo con el icono del programa: sin el, se queda fuera (no con el de WinForms).
Assert-True 'Arranque: el icono de la app existe' (Test-Path -LiteralPath (Join-Path $Root 'icon.ico'))
# Las ventanas lo leen de ahi en vez de dibujarlo (mas rapido): tiene que ser EL MISMO dibujo. Si se
# cambia el dibujo (New-CvGuiAppBitmap), hay que regenerarlo con manual\generar-logo.ps1.
Assert-Eq   'Icono: icon.ico es el dibujo de New-CvGuiAppBitmap' ([Convert]::ToBase64String((Get-CvGuiAppIconBytes))) ([Convert]::ToBase64String([System.IO.File]::ReadAllBytes((Join-Path $Root 'icon.ico'))))
$splOsc = Start-CvSplashWindow -Title 'x' -Text 'x' -TimeoutSec 30 -Dark $true -IconPath (Join-Path $Root 'icon.ico')
if ($null -ne $splOsc) {
    $espera = [Diagnostics.Stopwatch]::StartNew()
    while (-not [bool]$splOsc.State.Shown -and $espera.Elapsed.TotalSeconds -lt 10) { Start-Sleep -Milliseconds 50 }
    Assert-Eq   'Arranque oscuro: lleva sus colores' '32,32,32' (@($splOsc.State.Colors.Bottom) -join ',')
    Assert-Eq   'Arranque: con el icono del programa' (Join-Path $Root 'icon.ico') "$($splOsc.State.Icon)"

    Stop-CvSplashWindow -Splash $splOsc
    Assert-True 'Arranque oscuro: se cierra' ([bool]$splOsc.Handle.IsCompleted)
}
Assert-Eq   'Arranque: sin pantalla, cambiar el texto no rompe' $null (Set-CvSplashText -Splash $null -Text 'x')
Stop-CvSplashWindow -Splash $null
$spl = Start-CvSplashWindow -Title 'ConvertVideo 0.0.0' -Text (Get-CvText -Key 'splash.modulos') -TimeoutSec 30
Assert-True 'Arranque: se abre' ($null -ne $spl)
if ($null -ne $spl) {
    $espera = [Diagnostics.Stopwatch]::StartNew()
    while (-not [bool]$spl.State.Shown -and $espera.Elapsed.TotalSeconds -lt 10) { Start-Sleep -Milliseconds 50 }
    if (-not [bool]$spl.State.Shown) {
        Write-Skip 'Arranque: se ve sin que este hilo haga nada' 'sin entorno grafico'
    } else {
        Assert-True 'Arranque: se ve sin que este hilo haga nada' ([bool]$spl.State.Shown)
        Set-CvSplashText -Splash $spl -Text (Get-CvText -Key 'splash.ventana')
        Assert-Eq   'Arranque: el texto le llega' (Get-CvText -Key 'splash.ventana') "$($spl.State.Text)"
    }
    Stop-CvSplashWindow -Splash $spl
    Assert-True 'Arranque: se cierra y suelta su hilo' ([bool]$spl.Handle.IsCompleted)
}
# Un plazo cumplido la cierra aunque nadie se lo pida (si quien la abrio se muere, no se queda).
$splT = Start-CvSplashWindow -Title 'x' -Text 'x' -TimeoutSec 5 -IconPath (Join-Path $tmpRoot 'no-hay.ico')
Assert-Eq   'Arranque: sin icono, no lo inventa' '' "$($splT.State.Icon)"
if ($null -ne $splT) {
    $espera = [Diagnostics.Stopwatch]::StartNew()
    while (-not $splT.Handle.IsCompleted -and $espera.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 100 }
    Assert-True 'Arranque: se cierra sola al cumplir el plazo' ([bool]$splT.Handle.IsCompleted)
    Stop-CvSplashWindow -Splash $splT
}


# La lista SIGUE al archivo que se esta codificando: si se sale de la zona visible se mueve sola,
# y si te has ido tu a mirar otra parte se calla (Get-CvQueueFollowPlan).
$rngUno = Get-CvQueueWorkingRange -Rows $rows
Assert-Eq   'En curso: la fila que se codifica' 1 ([int]$rngUno.First)
Assert-Eq   'En curso: y es la unica'           1 ([int]$rngUno.Last)
$rngDos = Get-CvQueueWorkingRange -Rows @(
    [pscustomobject]@{ State = 'done' }
    [pscustomobject]@{ State = 'working' }
    [pscustomobject]@{ State = 'queued' }
    [pscustomobject]@{ State = 'working' }
)
Assert-Eq   'En curso: con varios workers, el bloque' '1|3' (@($rngDos.First, $rngDos.Last) -join '|')
$rngCero = Get-CvQueueWorkingRange -Rows @([pscustomobject]@{ State = 'queued' })
Assert-Eq   'En curso: nada codificando' '-1|-1' (@($rngCero.First, $rngCero.Last) -join '|')

# La fila en curso NO se ve: hay que ir a por ella.
$plFuera = Get-CvQueueFollowPlan -HasRow $true -Visible $false
Assert-True 'Seguir: fila en curso fuera -> se mueve' ([bool]$plFuera.Scroll)
$plDentro = Get-CvQueueFollowPlan -HasRow $true -Visible $true
Assert-Eq   'Seguir: si ya se ve, no se toca' $false ([bool]$plDentro.Scroll)
# Te has ido TU a otra parte (el scroll esta en otro sitio y no lo movio la ventana): se suelta.
$plUser = Get-CvQueueFollowPlan -HasRow $true -Visible $false -Moved $true
Assert-Eq   'Seguir: te vas tu -> se suelta'   $false ([bool]$plUser.Follow)
Assert-Eq   'Seguir: y no te devuelve el scroll' $false ([bool]$plUser.Scroll)
# Y vuelves a tenerla delante: se engancha otra vez.
$plBack = Get-CvQueueFollowPlan -HasRow $true -Visible $true -Moved $true -Following $false
Assert-True 'Seguir: vuelves a ella -> se engancha' ([bool]$plBack.Follow)
# La lista RECIEN reconstruida vuelve arriba sola: eso no es que hayas movido tu (-Moved $false).
$plRebuild = Get-CvQueueFollowPlan -HasRow $true -Visible $false -Moved $false
Assert-True 'Seguir: reconstruir la lista no cuenta como scroll tuyo' ([bool]$plRebuild.Scroll)
# Ya suelta, el temporizador no la vuelve a enganchar solo.
$plSuelta = Get-CvQueueFollowPlan -HasRow $true -Visible $false -Following $false
Assert-Eq   'Seguir: suelta, sigue suelta' $false ([bool]$plSuelta.Scroll)
Assert-Eq   'Seguir: sin nada codificando, nada' $false ([bool](Get-CvQueueFollowPlan -HasRow $false -Visible $false).Scroll)
Assert-Eq   'Seguir: apagado en config, nada'    $false ([bool](Get-CvQueueFollowPlan -HasRow $true -Visible $false -Enabled $false).Scroll)
# La lista se mueve POCO: solo cuando se pone a codificar OTRO archivo. Que la fila en curso se
# salga de la vista por cualquier otro motivo no la mueve (moverla mientras la usas es peor).
Assert-Eq   'Seguir: mismo archivo, no se mueve' $false ([bool](Get-CvQueueFollowPlan -HasRow $true -Visible $false -Changed $false).Scroll)
# Y mientras la estas usando (raton apretado o acabas de marcar filas) no se mueve NADA: ni siquiera
# se da por visto el archivo, para volver a mirarlo cuando la sueltes.
$plBusy = Get-CvQueueFollowPlan -HasRow $true -Visible $false -Busy $true
Assert-Eq   'Seguir: la estas usando, no se mueve' $false ([bool]$plBusy.Scroll)
Assert-True 'Seguir: y no da nada por visto'       ([bool]$plBusy.Hold)
Assert-Eq   'Seguir: libre, no queda nada pendiente' $false ([bool](Get-CvQueueFollowPlan -HasRow $true -Visible $false).Hold)
# La clave del bloque en curso va por NOMBRE: cambiar de archivo si cuenta, moverse de fila no.
$kA = Get-CvQueueWorkingRange -Rows @(
    [pscustomobject]@{ State = 'queued';  Name = 'Serie_1x01' }
    [pscustomobject]@{ State = 'working'; Name = 'Serie_1x02' }
)
$kB = Get-CvQueueWorkingRange -Rows @(
    [pscustomobject]@{ State = 'queued';  Name = 'Serie_1x00' }
    [pscustomobject]@{ State = 'queued';  Name = 'Serie_1x01' }
    [pscustomobject]@{ State = 'working'; Name = 'Serie_1x02' }
)
Assert-Eq   'En curso: la clave no cambia al bajar de fila' "$($kA.Key)" "$($kB.Key)"
Assert-True 'En curso: pero si al cambiar de archivo' ("$($kA.Key)" -ne "$((Get-CvQueueWorkingRange -Rows @([pscustomobject]@{ State = 'working'; Name = 'Serie_1x03' })).Key)")

# Cuando se puede pulsar 'Iniciar': COMPLETA hasta el maximo de workers (nunca abre un grupo
# entero encima de los que ya hay), asi que con menos que el maximo en marcha sigue encendido.
Assert-True 'Iniciar: con cola y sin workers'  (Get-CvQueueStartState -Queued 3 -Live 0).Enabled
Assert-Eq   'Iniciar: con el maximo en marcha' $false (Get-CvQueueStartState -Queued 3 -Live 2 -Max 2).Enabled
Assert-True 'Iniciar: y dice por que'          ((Get-CvQueueStartState -Queued 3 -Live 2 -Max 2).Tip -match '2 worker')
Assert-Eq   'Iniciar: con 1 de max 1'          $false (Get-CvQueueStartState -Queued 3 -Live 1).Enabled
$sIni = Get-CvQueueStartState -Queued 5 -Live 1 -Max 3
Assert-True 'Iniciar: por debajo del maximo'   $sIni.Enabled
Assert-Eq   'Iniciar: abre solo los que faltan' 2 $sIni.Open
Assert-Eq   'Iniciar: sin nada en cola'        $false (Get-CvQueueStartState -Queued 0 -Live 0).Enabled
# Con una parada pedida, 'Iniciar' la ANULA (antes se quedaba apagado hasta que terminaban los
# archivos en curso): con el maximo ya en marcha no abre ninguno, solo deja que sigan.
$sIni = Get-CvQueueStartState -Queued 3 -Live 2 -Max 2 -Stopping $true
Assert-True 'Iniciar: con parada pedida'       $sIni.Enabled
Assert-Eq   'Iniciar: y no abre mas del maximo' 0 $sIni.Open
$sIni = Get-CvQueueStartState -Queued 3 -Live 1 -Max 2 -Stopping $true
Assert-Eq   'Iniciar: parada con hueco abre 1' 1 $sIni.Open
Assert-True 'Iniciar: parada sin workers'      (Get-CvQueueStartState -Queued 3 -Live 0 -Stopping $true).Enabled
# Recien pulsado: los workers tardan segundos en publicar su estado y el boton NO puede seguir activo
# en ese hueco (es justo cuando se vuelve a pulsar sin querer), haya o no otros vivos.
Assert-Eq   'Iniciar: recien arrancado'        $false (Get-CvQueueStartState -Queued 3 -Live 0 -JustStarted $true).Enabled
Assert-True 'Iniciar: y lo dice'               ((Get-CvQueueStartState -Queued 3 -Live 0 -JustStarted $true).Tip -match 'arrancando')
Assert-Eq   'Iniciar: recien completado'       $false (Get-CvQueueStartState -Queued 3 -Live 1 -Max 3 -JustStarted $true).Enabled
# Cuantos abre: los que faltan hasta el maximo, nunca mas que archivos pendientes, nunca negativo.
Assert-Eq   'Abre: sin ninguno vivo'           2 (Get-CvQueueStartCount -Max 2 -Live 0 -Pending 5)
Assert-Eq   'Abre: los que faltan'             1 (Get-CvQueueStartCount -Max 3 -Live 2 -Pending 5)
Assert-Eq   'Abre: no mas que pendientes'      1 (Get-CvQueueStartCount -Max 4 -Live 0 -Pending 1)
Assert-Eq   'Abre: con el maximo, ninguno'     0 (Get-CvQueueStartCount -Max 2 -Live 2 -Pending 5)
Assert-Eq   'Abre: maximo bajado, ninguno'     0 (Get-CvQueueStartCount -Max 1 -Live 3 -Pending 5)

# Con filas marcadas, 'Iniciar' PREGUNTA en vez de dar por hecho que la seleccion era una orden:
# marcar una fila es tambien como se lee su resumen (paso de verdad: se codifico un solo archivo,
# empezando por el 15 de la lista, y parecia que el reparto estaba roto).
$scSub = Get-CvQueueStartScope -Selected 1 -Total 22
Assert-True 'Ambito: con 1 de 22 pregunta'     $scSub.Ask
Assert-Eq   'Ambito: tres salidas'           3 @($scSub.Options).Count
Assert-Eq   'Ambito: en orden'                'sel|all|cancel' ((@($scSub.Options | ForEach-Object { $_.Value })) -join '|')
Assert-True 'Ambito: dice cuantos'             ($scSub.Message -match '1 archivo\(s\) marcados de los 22')
Assert-Eq   'Ambito: sin seleccion no pregunta' $false (Get-CvQueueStartScope -Selected 0 -Total 22).Ask
Assert-Eq   'Ambito: con TODO marcado tampoco' $false (Get-CvQueueStartScope -Selected 22 -Total 22).Ask

# El trozo de log de UN archivo: un worker encadena varios en el mismo log, asi que para mirar uno
# hay que quedarse con su tramo (de su 'CODIFICANDO:' al del siguiente).
$logLines = @(
    '[GLOBAL] [WORKER] - Buscando archivos preparados...'
    '[WORKER] CODIFICANDO: Serie_1x01'
    '   [VIDEO] - paso 1 de la primera'
    '   [OK] - terminada la primera'
    '[WORKER] CODIFICANDO: Serie_1x02'
    '   [VIDEO] - paso 1 de la segunda'
    '   [ERROR] - fallo la segunda'
)
$sec1 = Get-CvLogSection -Lines $logLines -Name 'Serie_1x01'
Assert-True 'Tramo: empieza en su CODIFICANDO' ($sec1 -match 'CODIFICANDO: Serie_1x01')
Assert-True 'Tramo: lleva lo suyo'             ($sec1 -match 'paso 1 de la primera')
Assert-True 'Tramo: no se cuela el siguiente'  (-not ($sec1 -match 'Serie_1x02'))
$sec2 = Get-CvLogSection -Lines $logLines -Name 'Serie_1x02'
Assert-True 'Tramo: el ultimo llega al final'  ($sec2 -match 'fallo la segunda')
Assert-Eq   'Tramo: archivo que no esta'  '' (Get-CvLogSection -Lines $logLines -Name 'Serie_9x09')
Assert-Eq   'Tramo: sin lineas'           '' (Get-CvLogSection -Lines @() -Name 'Serie_1x01')
# Con reintentos manda la ULTIMA vez que se intento (es como quedo la cosa).
$logRetry = @('[WORKER] CODIFICANDO: X', '   intento 1', '[WORKER] CODIFICANDO: X', '   intento 2')
Assert-True 'Tramo: con reintentos, el ultimo' ((Get-CvLogSection -Lines $logRetry -Name 'X') -match 'intento 2')
# El nombre, EXACTO y como texto: los corchetes no son un comodin, y 'Peli' no es 'Peli 2'.
$logRaro = @('[WORKER] CODIFICANDO: Peli 2', '   de la dos', '[WORKER] CODIFICANDO: Peli [1080p]', '   de la de corchetes', '[WORKER] CODIFICANDO: Peli', '   de la uno')
Assert-True 'Tramo: con corchetes se encuentra'   ((Get-CvLogSection -Lines $logRaro -Name 'Peli [1080p]') -match 'de la de corchetes')
Assert-True 'Tramo: Peli no es Peli 2'            ((Get-CvLogSection -Lines $logRaro -Name 'Peli') -match 'de la uno')
Assert-True 'Tramo: y Peli 2 es Peli 2'           ((Get-CvLogSection -Lines $logRaro -Name 'Peli 2') -match 'de la dos')
# Un log escrito en INGLES (otra sesion) tambien se trocea: las marcas salen de cada idioma.
Assert-True 'Tramo: marcas de los dos idiomas'    ((@(Get-CvLogSectionMarkers) -contains 'CODIFICANDO:') -and (@(Get-CvLogSectionMarkers) -contains 'ENCODING:'))
$logEn = @('[WORKER] ENCODING: A', '   la a', '[WORKER] ENCODING: B', '   la b')
Assert-True 'Tramo: log en ingles'                ((Get-CvLogSection -Lines $logEn -Name 'A') -match 'la a' -and -not ((Get-CvLogSection -Lines $logEn -Name 'A') -match 'la b'))

# Aviso al cerrar con workers vivos: el catalogo de salidas y su texto (puros).
$clo = @(Get-CvQueueCloseActions)
Assert-Eq   'Cierre: cuatro salidas'   4 $clo.Count
Assert-Eq   'Cierre: en orden'         'background|stop|kill|cancel' ((@($clo | ForEach-Object { $_.Value })) -join '|')
Assert-True 'Cierre: todas con texto'  (@($clo | Where-Object { "$($_.Text)" -eq '' }).Count -eq 0)
Assert-True 'Cierre: dice que no para' ((Get-CvQueueCloseMessage -Workers 2) -match 'NO lo para')
Assert-True 'Cierre: 1 worker en singular' ((Get-CvQueueCloseMessage -Workers 1) -match 'Hay 1 worker codificando')
Assert-True 'Cierre: N workers en plural'  ((Get-CvQueueCloseMessage -Workers 3) -match 'Hay 3 workers codificando')

$sum = Get-CvQueueSummaryLine -Totals $tot -Workers 2 -Stopping $false
Assert-True 'Resumen: cuenta archivos'  ($sum -match '5 archivo')
# Los TROZOS de color de esa linea (fase A5): juntos dan la misma linea; lo que tiene problema, en rojo.
$totP = [pscustomobject]@{ Total = 6; Working = 1; Queued = 1; Pending = 1; Done = 1; Partial = 1; Stale = 1 }
$parts = @(Get-CvQueueSummaryParts -Totals $totP -Workers 1 -Stopping $true)
Assert-Eq   'Totales: los trozos dan la misma linea'  (Get-CvQueueSummaryLine -Totals $totP -Workers 1 -Stopping $true) ((@($parts | ForEach-Object { $_.Text })) -join '')
Assert-Eq   'Totales: sin terminar y huerfano, en rojo' 2 @($parts | Where-Object { $_.Role -eq 'error' }).Count
Assert-Eq   'Totales: sin preparar y la parada, en naranja' 2 @($parts | Where-Object { $_.Role -eq 'warn' }).Count
Assert-Eq   'Totales: todo bien, nada en rojo' 0 @(Get-CvQueueSummaryParts -Totals ([pscustomobject]@{ Total = 2; Done = 2 }) | Where-Object { $_.Role -in @('error', 'warn') }).Count
# Listas COMPACTAS del editor del job (fase A6): al alto de sus pistas, entre el minimo y el maximo.
$lh = Get-CvJobListHeights -AudioCount 2 -SubCount 20 -RowHeight 18 -HeaderHeight 24 -Chrome 70 -MinRows 3 -MaxRows 8 -Current 600
Assert-Eq   'Listas job: pocas pistas, el minimo'   (24 + 3 * 18 + 4 + 70) $lh.Audio
Assert-Eq   'Listas job: muchas, el maximo'         (24 + 8 * 18 + 4 + 70) $lh.Subs
Assert-Eq   'Listas job: cuanto cambia la ventana'  (($lh.Audio + $lh.Subs) - 600) $lh.Delta
Assert-Eq   'Listas job: sin medida previa, no se mueve' 0 (Get-CvJobListHeights -AudioCount 4 -SubCount 4).Delta
Assert-True 'Escaneo plegado: dice los tres valores' ((Get-CvJobScanSummary -Start '120' -Duration '30' -Samples '6') -match '120\D+30\D+6\D')
Assert-True 'Resumen: cuenta workers'   ($sum -match '2 worker')
Assert-True 'Resumen: sin parada no avisa' ($sum -notmatch 'PARADA')
Assert-True 'Resumen: con parada avisa'    ((Get-CvQueueSummaryLine -Totals $tot -Workers 1 -Stopping $true) -match 'PARADA PEDIDA')

# Selector de logs: solo los transcripts de Convert, y marcando el del worker vivo.
$logLive = Join-Path $ctx.Logs 'Convert_20260919_101010_1234.log'
Set-Content -Path $logLive -Value 'linea' -Encoding UTF8
Set-Content -Path (Join-Path $ctx.Logs 'setup_20260919_101010_1234.log') -Value 'otro' -Encoding UTF8
$fakeW = @([pscustomobject]@{ Pid = 1234; Alive = $true; Log = $logLive })
$choices = @(Get-CvConvertLogChoices -Context $ctx -Workers $fakeW)
Assert-Eq   'Logs: solo los de Convert' 1 $choices.Count
Assert-Eq   'Logs: el del worker vivo'  1234 $choices[0].WorkerPid
Assert-True 'Logs: lo marca en el texto' ($choices[0].Text -match 'en curso')


# ================================================================================================
# CATALOGOS DE LAYOUT: las filas y las columnas de las ventanas son DATOS, asi que se revisan aqui
# sin abrir ninguna. Lo que se mira es lo que rompe una ventana de verdad: un tipo de control que
# el constructor no sabe montar, dos controles con el mismo nombre (Controls.Find devolveria dos y
# la ventana engancharia el manejador al que no es) o una columna sin ancho.
Write-Host "`nCatalogos de layout (filas y columnas)" -ForegroundColor Cyan

$kinds = @('label', 'text', 'check', 'button', 'combo', 'flow')

# Una celda 'flow' lleva controles DENTRO (Items): cuentan como los demas, porque la ventana los
# coge por su nombre igual que a los de primer nivel.
function Expand-CatalogCells {
    param($Rows)
    $out = @()
    foreach ($r in @($Rows)) {
        foreach ($c in @($r.Cells)) {
            $out += $c
            foreach ($sub in @($c.Items | Where-Object { $null -ne $_ })) { $out += $sub }
        }
    }
    return ,$out
}

$vRows = Get-CvJobVideoRows
Assert-Eq   'Video: cinco filas'             5 $vRows.Count
$vCells = Expand-CatalogCells -Rows $vRows
Assert-True 'Video: todas las celdas son de un tipo conocido' (@($vCells | Where-Object { $kinds -notcontains "$($_.Kind)" }).Count -eq 0)
$vNames = @($vCells | ForEach-Object { "$($_.Name)" } | Where-Object { $_ -ne '' })
Assert-Eq   'Video: catorce controles con nombre' 14 $vNames.Count
Assert-Eq   'Video: ningun nombre repetido'  $vNames.Count @($vNames | Sort-Object -Unique).Count
Assert-True 'Video: todos se llaman cvJob*'  (@($vNames | Where-Object { -not $_.StartsWith('cvJob') }).Count -eq 0)
# La fila de 'quedarse con el original' ocupa el ancho entero: si no, el texto sale cortado.
$keep = @($vCells | Where-Object { "$($_.Name)" -eq 'cvJobKeepOriginal' })[0]
Assert-Eq   'Video: la de quedarse con el original ocupa cuatro columnas' 4 ([int]$keep.Span)

# Los tres campos del escaneo de bordes van DENTRO de una celda, no en columnas sueltas: si se
# pusieran como celdas, cada una se comeria una columna y descuadraria las demas filas.
$scan = @(@($vRows | ForEach-Object { $_.Cells } ) | Where-Object { "$($_.Kind)" -eq 'flow' })
Assert-Eq   'Video: una sola celda con controles dentro' 1 $scan.Count
Assert-Eq   'Video: la del escaneo lleva tres campos' 3 (@($scan[0].Items | Where-Object { "$($_.Kind)" -eq 'text' }).Count)

foreach ($par in @(
    @{ N = 'audio'; C = (Get-CvJobAudioColumns); T = 7 }
    @{ N = 'subs';  C = (Get-CvJobSubColumns);   T = 5 }
    @{ N = 'cola';  C = (Get-CvQueueColumns);    T = 9 }
    @{ N = 'preparar'; C = (Get-CvPrepareColumns); T = 4 }
)) {
    $cols = @($par.C)
    Assert-Eq   ("Columnas {0}: cuantas hay" -f $par.N)       ([int]$par.T) $cols.Count
    Assert-True ("Columnas {0}: todas con texto y ancho" -f $par.N) (@($cols | Where-Object { "$($_.Text)" -eq '' -or [int]$_.Width -le 0 }).Count -eq 0)
    $keys = @($cols | ForEach-Object { "$($_.Key)" })
    Assert-Eq   ("Columnas {0}: ninguna clave repetida" -f $par.N) $keys.Count @($keys | Sort-Object -Unique).Count
}

# El numero magico que ya no hay que recordar: la de progreso se busca por su clave.
$qCols = Get-CvQueueColumns
$iPr   = Get-CvGuiCatalogIndex -Items $qCols -Key 'prog'
Assert-Eq   'Cola: la columna de progreso se encuentra por su clave' 'Progreso' "$($qCols[$iPr].Text)"
Assert-Eq   'Catalogo: una clave que no esta da -1' -1 (Get-CvGuiCatalogIndex -Items $qCols -Key 'noexiste')
# Celdas POR CLAVE: cada texto cae en la columna de su Key, este donde este; lo que falta, ''; una
# Key que el catalogo no tiene lanza (seria una celda que no se ve).
$ccCols = @(@{ Key = 'a' }, @{ Key = 'b' }, @{ Key = 'c' })
Assert-Eq   'Celdas: en el orden del catalogo'  'A||C' ((Get-CvGuiCatalogCells -Columns $ccCols -Cells @{ c = 'C'; a = 'A' }) -join '|')
$ccFallo = $false
try { [void](Get-CvGuiCatalogCells -Columns $ccCols -Cells @{ z = 'Z' }) } catch { $ccFallo = $true }
Assert-True 'Celdas: una clave sin columna lanza' $ccFallo
# La fila de la cola sale del catalogo: tantas celdas como columnas y cada dato en la suya.
$qrCells = @(Format-CvQueueRow -Row ([pscustomobject]@{ Name = 'Serie_7x01'; SizeKb = 2048; State = 'queued'; StateText = 'En cola'; WorkerPid = 4321; HasJob = $false }))
Assert-Eq   'Fila cola: una celda por columna'   $qCols.Count $qrCells.Count
Assert-Eq   'Fila cola: el nombre en su columna' 'Serie_7x01' $qrCells[(Get-CvGuiCatalogIndex -Items $qCols -Key 'file')]
Assert-Eq   'Fila cola: el worker en su columna' '#4321' $qrCells[(Get-CvGuiCatalogIndex -Items $qCols -Key 'worker')]
Assert-Eq   'Fila cola: el estado en su columna' 'En cola' $qrCells[(Get-CvGuiCatalogIndex -Items $qCols -Key 'state')]
# Anchos recordados POR CLAVE: se apuntan por Key y se recuperan en el orden del catalogo, aunque se
# hayan apuntado en otro; una Key que ya no existe se ignora; la que se estira sola, no se toca.
$cwSaved = ConvertTo-CvGuiColumnWidths -Columns $ccCols -Widths @(100, 200, 300)
Assert-Eq   'Anchos: se apuntan por Key'          'a=100,b=200,c=300' ((@($cwSaved.Keys) | ForEach-Object { "$_=$($cwSaved[$_])" }) -join ',')
$cwRes = Resolve-CvGuiColumnWidths -Columns @(@{ Key = 'c' }, @{ Key = 'a' }, @{ Key = 'n' }) -Saved $cwSaved
Assert-Eq   'Anchos: cada uno a su columna'       '300|100|' (@($cwRes | ForEach-Object { "$_" }) -join '|')
$cwJson = ConvertFrom-Json '{"a":150,"b":5,"viejo":90}'
$cwR1 = Resolve-CvGuiColumnWidths -Columns @(@{ Key = 'a' }, @{ Key = 'b' }) -Saved $cwJson
Assert-Eq   'Anchos: leidos del JSON, fuera de rango no' '150|' (@($cwR1 | ForEach-Object { "$_" }) -join '|')
$cwR2 = Resolve-CvGuiColumnWidths -Columns @(@{ Key = 'a' }, @{ Key = 'b' }) -Saved $cwSaved -Skip @('a')
Assert-Eq   'Anchos: la que se estira no se toca' '|200' (@($cwR2 | ForEach-Object { "$_" }) -join '|')
# La lista de antes (por posicion): vale solo si tiene tantos anchos como columnas.
$cwR3 = Resolve-CvGuiColumnWidths -Columns @(@{ Key = 'a' }, @{ Key = 'b' }) -Saved @(10, 2) -Min 5
Assert-Eq   'Anchos: la lista de antes, si cuadra' '10|' (@($cwR3 | ForEach-Object { "$_" }) -join '|')
$cwR4 = Resolve-CvGuiColumnWidths -Columns @(@{ Key = 'a' }, @{ Key = 'b' }) -Saved @(100, 200, 300)
Assert-Eq   'Anchos: la lista de antes, si no cuadra, nada' '|' (@($cwR4 | ForEach-Object { "$_" }) -join '|')
# 'Guardar y siguiente' del editor: el SIGUIENTE editable por debajo en la cola (sin preparar, en
# cola o sin worker); se salta lo que se codifica, lo hecho y lo que quedo a medias, y no da la vuelta.
$nxRows = @(
    [pscustomobject]@{ Name = 'A'; State = 'queued' }
    [pscustomobject]@{ Name = 'B'; State = 'working' }
    [pscustomobject]@{ Name = 'C'; State = 'done' }
    [pscustomobject]@{ Name = 'D'; State = 'pending' }
    [pscustomobject]@{ Name = 'E'; State = 'partial' }
    [pscustomobject]@{ Name = 'F'; State = 'stale' }
)
Assert-Eq   'Siguiente: salta lo que no se edita' 'D' "$((Get-CvQueueNextEditable -Rows $nxRows -After 'A').Name)"
Assert-Eq   'Siguiente: tambien sin worker'       'F' "$((Get-CvQueueNextEditable -Rows $nxRows -After 'D').Name)"
Assert-True 'Siguiente: el ultimo, ninguno'       ($null -eq (Get-CvQueueNextEditable -Rows $nxRows -After 'F'))
# No vuelve a empezar por arriba: la unica editable esta ENCIMA.
$nxArriba = @(
    [pscustomobject]@{ Name = 'P'; State = 'pending' }
    [pscustomobject]@{ Name = 'Q'; State = 'done' }
    [pscustomobject]@{ Name = 'R'; State = 'working' }
)
Assert-True 'Siguiente: no vuelve arriba'         ($null -eq (Get-CvQueueNextEditable -Rows $nxArriba -After 'Q'))
Assert-True 'Siguiente: uno que ya no esta'       ($null -eq (Get-CvQueueNextEditable -Rows $nxRows -After 'Z'))
Assert-Eq   'Editable: sin preparar, en cola, sin worker' 'A|D|F' ((@($nxRows | Where-Object { Test-CvQueueRowEditable -Row $_ }) | ForEach-Object { $_.Name }) -join '|')

foreach ($par in @(
    @{ N = 'audio'; I = (Get-CvJobAudioBarItems) }
    @{ N = 'subs';  I = (Get-CvJobSubBarItems) }
)) {
    $items = @($par.I)
    Assert-True ("Barra {0}: todos los controles son de un tipo conocido" -f $par.N) (@($items | Where-Object { $kinds -notcontains "$($_.Kind)" }).Count -eq 0)
    $nm = @($items | ForEach-Object { "$($_.Name)" } | Where-Object { $_ -ne '' })
    Assert-Eq   ("Barra {0}: ningun nombre repetido" -f $par.N) $nm.Count @($nm | Sort-Object -Unique).Count
    # Lo que no es etiqueta tiene que poder engancharse a un manejador, asi que necesita nombre.
    Assert-True ("Barra {0}: todo lo que no es etiqueta tiene nombre" -f $par.N) (@($items | Where-Object { "$($_.Kind)" -ne 'label' -and "$($_.Name)" -eq '' }).Count -eq 0)
}


# ================================================================================================
Write-Host "`nAtajos de teclado de la cola" -ForegroundColor Cyan

$ata = Get-CvQueueShortcuts
Assert-True 'Atajos: hay catalogo'                    ($ata.Count -ge 4)
Assert-True 'Atajos: todos con tecla y rotulo'        (@($ata | Where-Object { "$($_.Key)" -eq '' -or "$($_.Label)" -eq '' }).Count -eq 0)
# Dos atajos con la MISMA combinacion serian una lotería: gana el primero y el otro no existe.
$combos = @($ata | ForEach-Object { "{0}|{1}" -f $_.Key, [bool]$_.Ctrl })
Assert-Eq   'Atajos: ninguna combinacion repetida'    $combos.Count @($combos | Sort-Object -Unique).Count
# Cada entrada hace UNA cosa: pulsar un boton o una accion propia, no las dos ni ninguna.
Assert-True 'Atajos: cada uno hace una sola cosa'     (@($ata | Where-Object { ("$($_.Button)" -ne '') -eq ("$($_.Action)" -ne '') }).Count -eq 0)
Assert-True 'Atajos: los botones se llaman cv*'       (@($ata | Where-Object { "$($_.Button)" -ne '' -and -not "$($_.Button)".StartsWith('cv') }).Count -eq 0)

# La resolucion: la tecla sola no es la tecla con Control, y al reves.
Assert-Eq   'Atajos: F5 es actualizar'                'cvRefresh' "$((Find-CvQueueShortcut -Key 'F5').Button)"
Assert-Eq   'Atajos: F2 es editar el job'             'cvPrepareGui' "$((Find-CvQueueShortcut -Key 'F2').Button)"
Assert-Eq   'Atajos: F9 arranca'                      'cvStart' "$((Find-CvQueueShortcut -Key 'F9').Button)"
Assert-Eq   'Atajos: Esc para'                        'cvStop'  "$((Find-CvQueueShortcut -Key 'Escape').Button)"
Assert-True 'Atajos: y Esc pregunta antes'            ([bool](Find-CvQueueShortcut -Key 'Escape').Ask)
Assert-Eq   'Atajos: Ctrl+F5 no es F5'                $null (Find-CvQueueShortcut -Key 'F5' -Ctrl $true)
Assert-Eq   'Atajos: una tecla cualquiera, nada'      $null (Find-CvQueueShortcut -Key 'F12')
# Lo que un campo de texto necesita para si solo vale con el foco en la LISTA.
Assert-Eq   'Atajos: Ctrl+A fuera de la lista, nada'  $null (Find-CvQueueShortcut -Key 'A' -Ctrl $true)
Assert-Eq   'Atajos: y en la lista, seleccionar todo' 'marcar-todas' "$((Find-CvQueueShortcut -Key 'A' -Ctrl $true -InList $true).Action)"
# Las pestanas se piden POR NOMBRE, no por numero: 'tab0' no dice a donde va.
Assert-Eq   'Atajos: Ctrl+2 va a la pestana log'      'log' "$((Find-CvQueueShortcut -Key 'D2' -Ctrl $true).Tab)"
$pest = @($ata | Where-Object { "$($_.Action)" -eq 'tab' })
Assert-Eq   'Atajos: tres pestanas con atajo'         3 $pest.Count
Assert-True 'Atajos: y todas con un nombre conocido'  (@($pest | Where-Object { @('resumen', 'log', 'opciones') -notcontains "$($_.Tab)" }).Count -eq 0)
Assert-Eq   'Atajos: Intro fuera de la lista, nada'   $null (Find-CvQueueShortcut -Key 'Return')


# ================================================================================================
Write-Host "`nFinal del recorrido de preparar" -ForegroundColor Cyan

# Todo bien: en verde, y si la casilla lo pedia, la ventana se cierra sola.
$fin = Get-CvPrepareEndState -Done 3 -Manual 0 -Skipped 0 -Failed 0 -AutoClose
Assert-Eq   'Final: rol del resumen cuando ha ido bien' 'ok' "$($fin.Role)"
Assert-True 'Final: todo automatico, con la casilla, se cierra sola' $fin.Close
Assert-Eq   'Final: y no hay nada que explicar'          '' "$($fin.Reason)"
Assert-True 'Final: el resumen cuenta lo que ha hecho'      ("$($fin.Text)" -match '3')
# Con algo REVISADO a mano no se cierra sola: es lo que hay que mirar. Y dice por que.
$fin = Get-CvPrepareEndState -Done 3 -Manual 1 -AutoClose
Assert-True 'Final: con uno revisado NO se cierra sola' (-not $fin.Close)
Assert-Eq   'Final: y lo avisa en naranja'               'warn' "$($fin.Role)"
Assert-True 'Final: diciendo el motivo'                  ("$($fin.Reason)" -match [regex]::Escape((Get-CvText -Key 'prep.motivo.revision' -Values @(1))))
# Sin la casilla no se cierra nunca sola, haya ido como haya ido.
Assert-True 'Final: sin la casilla, no se cierra' (-not (Get-CvPrepareEndState -Done 3).Close)
# Con un error o cancelado, el aviso manda: se queda abierta aunque la casilla este marcada, porque
# ese resumen es el unico sitio donde se cuenta lo que ha pasado.
$fin = Get-CvPrepareEndState -Done 2 -Failed 1 -AutoClose
Assert-Eq   'Final: con un error, el resumen avisa'  'warn' "$($fin.Role)"
Assert-True 'Final: y la ventana NO se cierra sola'  (-not $fin.Close)
$fin = Get-CvPrepareEndState -Done 1 -Cancelled -AutoClose
Assert-Eq   'Final: cancelado tambien avisa'         'warn' "$($fin.Role)"
Assert-True 'Final: y tampoco se cierra sola'        (-not $fin.Close)
Assert-True 'Final: el resumen dice que se cancelo'  ("$($fin.Text)" -match (Get-CvText -Key 'prep.cancelado').Trim())
# Omitir un archivo (cerrar su editor sin guardar) es un final normal: lo ha decidido quien miraba.
$fin = Get-CvPrepareEndState -Done 1 -Skipped 2 -AutoClose
Assert-True 'Final: con omitidos tampoco se cierra sola' (-not $fin.Close)
Assert-True 'Final: y lo dice'                       ("$($fin.Reason)" -match [regex]::Escape((Get-CvText -Key 'prep.motivo.omitido' -Values @(2))))
# Sin la casilla no hay nada que explicar (no se iba a cerrar).
Assert-Eq   'Final: sin la casilla, sin motivo'      '' "$((Get-CvPrepareEndState -Done 1 -Manual 1).Reason)"
Assert-True 'Final: los motivos, todos'              ("$((Get-CvPrepareEndState -Done 1 -Manual 1 -Skipped 1 -Failed 1 -Cancelled -AutoClose).Reason)" -match (Get-CvText -Key 'prep.motivo.cancelado'))


# ================================================================================================
Write-Host "`nEditar la fila marcada: idioma y parametros del escaneo" -ForegroundColor Cyan

# El idioma se guarda como lo escribe la consola: minusculas y sin espacios. Un ' es' con un espacio
# delante no casaria con ningun filtro de idioma y la pista se quedaria fuera sin decir por que.
Assert-Eq 'Idioma: se quitan los espacios y baja a minusculas' 'es'  (ConvertTo-CvJobLangCode '  ES ')
Assert-Eq 'Idioma: tambien los de dentro'                      'spa' (ConvertTo-CvJobLangCode 'sp a')
Assert-Eq 'Idioma: vacio se queda vacio'                       ''    (ConvertTo-CvJobLangCode '   ')

# Los tres parametros del escaneo de bordes: lo tecleado manda, y lo que no vale cae en el valor de
# la configuracion (o en el minimo) en vez de dejar el escaneo mirando 0 puntos.
$ctxScan = [pscustomobject]@{
    BorderStart   = 300
    BorderDur     = 90
    BorderSamples = 6
}
$sv = Get-CvJobScanValues -Context $ctxScan -Start '120' -Duration '30' -Samples '9'
Assert-Eq 'Escaneo: se usa lo tecleado (inicio)'    120 $sv.Start
Assert-Eq 'Escaneo: se usa lo tecleado (duracion)'  30  $sv.Duration
Assert-Eq 'Escaneo: se usa lo tecleado (muestras)'  9   $sv.Samples
Assert-Eq 'Escaneo: nada que corregir'              0   @($sv.Fixed).Count
$sv = Get-CvJobScanValues -Context $ctxScan
Assert-Eq 'Escaneo: vacio = lo de la configuracion (inicio)'   300 $sv.Start
Assert-Eq 'Escaneo: vacio = lo de la configuracion (duracion)' 90  $sv.Duration
Assert-Eq 'Escaneo: vacio = lo de la configuracion (muestras)' 6   $sv.Samples
$sv = Get-CvJobScanValues -Context $ctxScan -Start 'hola' -Duration '0' -Samples '-4'
Assert-Eq 'Escaneo: lo que no es un numero cae en la configuracion' 300 $sv.Start
# El campo ensena los segundos que se van a escanear DE VERDAD: por debajo de 5 s el propio escaneo
# sube la ventana (Get-CvCropSampleWindow), asi que tecleando 0 se ven 5 y no un 0 que no seria.
Assert-Eq 'Escaneo: la muestra tiene el suelo del escaneo'          5   $sv.Duration
Assert-Eq 'Escaneo: y ese suelo es el mismo que usa el escaneo'     ([int](Get-CvCropSampleWindow -Duration 0)) $sv.Duration
Assert-Eq 'Escaneo: 0 muestras no mira nada: minimo 1'              1   $sv.Samples
Assert-Eq 'Escaneo: se dice que los tres se han corregido'          3   @($sv.Fixed).Count
Assert-Eq 'Escaneo: el inicio SI puede ser 0 (desde el principio)'  0   (Get-CvJobScanValues -Context $ctxScan -Start '0').Start


# ================================================================================================
Write-Host "`nGuiConvert - ventana de la cola (leida sin raton)" -ForegroundColor Cyan
# Los casos comprueban TEXTO, asi que el idioma se fija: con 'auto', en un Windows en
# otro idioma la bateria fallaria por traduccion y no por un fallo de verdad.
[void](Set-CvLanguage -Lang 'es')

$sta = ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA)
if (-not $sta) {
    Write-Skip 'Ventana de la cola' 'el host no es STA (usa -Sta)'
} elseif (-not (Initialize-CvGui)) {
    Write-Skip 'Ventana de la cola' 'sin entorno grafico'
} else {
    $t = New-Object System.Windows.Forms.Timer
    $t.Interval = 300
    $script:guiErr = ''
    $script:guiWaits = 0
    $t.Add_Tick({
        # ESPERAR a que la ventana este montada, no dar por hecho que a los X ms ya lo esta: con la
        # maquina ocupada (esta bateria detras de otra) llegaba a destiempo y fallaban 43 casos de
        # golpe, todos con valores vacios. Se reintenta hasta que la lista tiene filas.
        try {
            $fs = @([System.Windows.Forms.Application]::OpenForms)
            $lvs = $(if ($fs.Count -gt 0) { @($fs[0].Controls.Find('cvQueue', $true)) } else { @() })
            if ($lvs.Count -eq 0 -or $lvs[0].Items.Count -eq 0) {
                $script:guiWaits++
                if ($script:guiWaits -gt 60) { $t.Stop(); $script:guiErr = 'la ventana no llego a montarse'; $fs | ForEach-Object { $_.Close() } }
                return
            }
        } catch {
            $t.Stop(); $script:guiErr = "$_"
            foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            return
        }
        $t.Stop()
        try {
            $f   = @([System.Windows.Forms.Application]::OpenForms)[0]
            $lv  = $f.Controls.Find('cvQueue',  $true)[0]
            $tot = $f.Controls.Find('cvTotals', $true)[0]
            $bSt = $f.Controls.Find('cvStart',  $true)[0]
            $bSp = $f.Controls.Find('cvStop',   $true)[0]
            $bKl = $f.Controls.Find('cvKill',   $true)[0]
            $bEd = $f.Controls.Find('cvPrepareGui', $true)[0]
            $cmb = $f.Controls.Find('cvLogPick', $true)[0]
            $nw  = $f.Controls.Find('cvWorkers', $true)[0]

            $script:rowCount  = $lv.Items.Count
            $script:colCount  = $lv.Columns.Count
            $script:firstName = if ($lv.Items.Count -gt 0) { $lv.Items[0].Text } else { '' }
            # Los estados se leen de la propia lista, que es lo que ve el usuario.
            $script:states = (@($lv.Items | ForEach-Object { $_.SubItems[(Get-QCol 'state')].Text }) -join ',')
            $script:totals = $tot.Text
            # Botones: hay un archivo en cola -> se puede iniciar; hay un worker vivo -> se puede
            # parar y cancelar. NO se pulsan: 'Iniciar' abriria procesos de verdad y 'Cancelar ahora'
            # sacaria una confirmacion modal que dejaria la bateria colgada.
            # La cola sembrada tiene UN worker vivo y el maximo es 2: 'Iniciar' completa (abriria 1).
            $script:canStart = $bSt.Enabled
            $script:startText = "$($bSt.Text)"
            # Con el maximo bajado a 1 ya esta completa: se apaga al momento (sin Actualizar).
            $nw.Value = 1
            $script:canStartMax = $bSt.Enabled
            # Con una fila EN COLA marcada, 'Iniciar' pasa a trabajar solo con lo elegido y lo dice.
            foreach ($k in 0..($lv.Items.Count - 1)) {
                if ($lv.Items[$k].SubItems[(Get-QCol 'state')].Text -eq 'En cola') { $lv.Items[$k].Selected = $true }
            }
            # SIN pulsar Actualizar: marcar una fila tiene que bastar (la ventana ya no se refresca
            # sola, asi que si el texto dependiera del refresco no se enteraria hasta pulsarlo).
            $script:startTextSel = "$($bSt.Text)"
            # El menu contextual tiene que ofrecer lo mismo que el boton sobre lo elegido.
            $menu = $lv.ContextMenuStrip
            $menu.Show($lv, (New-Object System.Drawing.Point(5, 5)))   # dispara Opening (rellena textos)
            $menu.Close()
            $script:menuItems = (@($menu.Items | ForEach-Object { "$($_.Text)" }) -join '|')
            $script:menuStart = @($menu.Items | Where-Object { "$($_.Text)" -match 'Codificar solo' })[0].Enabled
            $nw.Value = 2
            $menu.Show($lv, (New-Object System.Drawing.Point(5, 5)))
            $menu.Close()
            $script:menuStartHueco = @($menu.Items | Where-Object { "$($_.Text)" -match 'Codificar solo' })[0].Enabled
            # Reproducir: con una fila EN COLA (sin salida todavia) solo se puede ver el original.
            $script:playIn1  = @($menu.Items | Where-Object { "$($_.Text)" -match 'Reproducir el ORIGINAL' })[0].Enabled
            $script:playOut1 = @($menu.Items | Where-Object { "$($_.Text)" -match 'Reproducir el CONVERTIDO' })[0].Enabled
            # Y sobre una ya HECHA (que si tiene salida), tambien el convertido.
            $lv.SelectedItems.Clear()
            foreach ($k in 0..($lv.Items.Count - 1)) {
                if ($lv.Items[$k].SubItems[(Get-QCol 'state')].Text -eq 'Hecho') { $lv.Items[$k].Selected = $true }
            }
            $menu.Show($lv, (New-Object System.Drawing.Point(5, 5)))
            $menu.Close()
            $script:playOut2 = @($menu.Items | Where-Object { "$($_.Text)" -match 'Reproducir el CONVERTIDO' })[0].Enabled
            $script:canStop  = $bSp.Enabled
            $script:canKill  = $bKl.Enabled
            # El grupo del ARCHIVO MARCADO de la barra: con la fila 'Hecho' marcada no hay nada que
            # parar ni que quitar; con la que se esta codificando, 'Parar este' se enciende.
            $bK1 = $f.Controls.Find('cvKillOne', $true)
            $bD1 = $f.Controls.Find('cvDropOne', $true)
            # Sin rotulo con el nombre: sobraba (la fila marcada ya se ve en la lista).
            $script:selGrp = ($bK1.Count -eq 1 -and $bD1.Count -eq 1 -and $f.Controls.Find('cvSelLabel', $true).Count -eq 0)
            if ($script:selGrp) {
                $script:killOneDone = $bK1[0].Enabled
                $guardaSel = @($lv.SelectedIndices | ForEach-Object { [int]$_ })
                $lv.SelectedItems.Clear()
                foreach ($k in 0..($lv.Items.Count - 1)) {
                    if ($lv.Items[$k].SubItems[(Get-QCol 'state')].Text -eq 'Codificando') { $lv.Items[$k].Selected = $true; $script:selRunName = $lv.Items[$k].Text; break }
                }
                $script:killOneRun = $bK1[0].Enabled
                $lv.SelectedItems.Clear()
                foreach ($k in $guardaSel) { $lv.Items[$k].Selected = $true }
            }
            # 'Preparar / editar' tiene que estar disponible SIN seleccionar nada: hay un archivo sin
            # preparar y el boton coge ese (si hiciera falta seleccionar antes, no se encontraria).
            $script:canEdit  = $bEd.Enabled
            $script:logItems = $cmb.Items.Count
            $script:multiSel = $lv.MultiSelect
            # La columna de progreso se estira con la ventana (no se queda en su ancho de partida).
            $iPrW = Get-QCol 'prog'
            $script:progW    = $lv.Columns[$iPrW].Width
            $script:otherW   = 0
            for ($ci = 0; $ci -lt $lv.Columns.Count; $ci++) { if ($ci -ne $iPrW) { $script:otherW += $lv.Columns[$ci].Width } }
            $script:colNames = (@($lv.Columns | ForEach-Object { "$($_.Text)" }) -join '|')
            $script:clientW  = $lv.ClientSize.Width
            # Pestana de resumen: al marcar una fila con job tiene que salir que se le va a hacer.
            $tabs = $f.Controls.Find('cvTabs', $true)[0]
            $sumBox = $f.Controls.Find('cvSummary', $true)[0]
            $script:tabNames  = (@($tabs.Tag.Texts) -join '|')
            $script:tabActive = "$(@($tabs.Tag.Texts)[[int]$tabs.Tag.Index])"
            # Contar las lineas ya no es un boton (el texto se cortaba segun fuente/DPI): es una
            # opcion del boton derecho SOBRE el resumen, con su linea de ayuda debajo para que se
            # sepa que esta ahi.
            $sumMenu = $sumBox.ContextMenuStrip
            $script:sumMenuItems = (@($sumMenu.Items | ForEach-Object { "$($_.Name)" }) -join '|')
            $script:hasCount  = ($null -ne $sumMenu -and @($sumMenu.Items | Where-Object { "$($_.Name)" -eq 'cvSumCount' }).Count -eq 1)
            $script:hasHint   = ($f.Controls.Find('cvSumHint', $true).Count -eq 1)
            # El divisor: la zona de abajo se puede agrandar arrastrando, y de serie se lleva un
            # buen trozo (antes era un 38% fijo y el resumen se quedaba corto).
            $sp = $f.Controls.Find('cvSplit', $true)[0]
            $script:splitOk   = ($null -ne $sp -and -not $sp.IsSplitterFixed)
            $script:splitFrac = [math]::Round($sp.SplitterDistance / [double]$sp.Height, 2)
            # Y se TIENE que ver: una franja ancha con su agarre pintado (si no, nadie lo descubre).
            $script:splitW    = [int]$sp.SplitterWidth
            foreach ($k in 0..($lv.Items.Count - 1)) { $lv.Items[$k].Selected = ($lv.Items[$k].SubItems[(Get-QCol 'state')].Text -eq 'En cola') }
            $f.Controls.Find('cvRefresh', $true)[0].PerformClick()
            $script:sumText = "$($sumBox.Text)"
            $script:sumRich = ($sumBox -is [System.Windows.Forms.RichTextBox])
            # Totales (fase A5): el texto de siempre y, debajo, sus trozos con color para pintarlos.
            $lt = $f.Controls.Find('cvTotals', $true)[0]
            $tp = @((Get-CvGuiMarks -Control $lt)['Parts'])
            $script:totParts = ($tp.Count -gt 0 -and ((@($tp | ForEach-Object { "$($_.Text)" }) -join '') -ceq "$($lt.Text)"))
            # ATAJOS, con la tecla de verdad sobre la ventana (OnKeyDown es protegido: reflexion).
            # Los botones tienen que existir -si no, el atajo no haría nada- y los que se prueban
            # aqui son los que NO abren dialogos: uno modal dejaria la bateria esperando un clic.
            $script:ataFaltan = @()
            $script:setupBtns = ($f.Controls.Find('cvSetupConfig', $true).Count -eq 1 -and $f.Controls.Find('cvSetupTools', $true).Count -eq 1)
            foreach ($a in (Get-CvQueueShortcuts)) {
                if ("$($a.Button)" -eq '') { continue }
                if ($f.Controls.Find("$($a.Button)", $true).Count -ne 1) { $script:ataFaltan += "$($a.Button)" }
            }
            $onKeyForm = $f.GetType().GetMethod('OnKeyDown', [System.Reflection.BindingFlags]'Instance, NonPublic')
            $pulsa = {
                param($Keys)
                $ka = New-Object object[] 1
                $ka[0] = (New-Object System.Windows.Forms.KeyEventArgs($Keys)).psobject.BaseObject
                [void]$onKeyForm.Invoke($f, $ka)
                [System.Windows.Forms.Application]::DoEvents()
            }
            # Ctrl+A con el foco en la lista: se marcan todas.
            $lv.Focus() | Out-Null
            $f.ActiveControl = $lv
            & $pulsa ([System.Windows.Forms.Keys]::A -bor [System.Windows.Forms.Keys]::Control)
            $script:ataTodas = ($lv.SelectedItems.Count -eq $lv.Items.Count -and $lv.Items.Count -gt 0)
            # Ctrl+2: a la pestana del log. Y Ctrl+1 para dejarlo como estaba.
            & $pulsa ([System.Windows.Forms.Keys]::D2 -bor [System.Windows.Forms.Keys]::Control)
            # La pagina que se ve, reconocida por lo que lleva dentro (su .Text esta vacio: las
            # pestanas son PROPIAS y el rotulo vive en la tira, no en la pagina).
            $paginaAhora = Get-CvGuiTabPage -Tabs $f.Controls.Find('cvTabs', $true)[0]
            $script:ataTabLog = ($null -ne $paginaAhora -and $paginaAhora.Controls.Find('cvLogText', $true).Count -eq 1)
            & $pulsa ([System.Windows.Forms.Keys]::D1 -bor [System.Windows.Forms.Keys]::Control)
            # Esc con 'Parar' APAGADO: no hace nada y, sobre todo, NO pregunta -si preguntara,
            # esta bateria se quedaria colgada esperando un clic en el dialogo-. Se APAGA a mano
            # para que el caso no dependa de si en ese momento habia workers de mentira.
            # SIN DoEvents entre apagarlo y mirarlo: con el, a veces saltaba el temporizador de la
            # ventana, el refresco volvia a ENCENDER 'Parar' (hay un worker vivo de mentira) y la
            # prueba fallaba sin que Esc hubiera hecho nada (era intermitente). Y lo que se mira es lo
            # que importa: que Esc NO ha pedido la parada.
            $bStop = $f.Controls.Find('cvStop', $true)[0]
            $bStop.Enabled = $false
            $kaEsc = New-Object object[] 1
            $kaEsc[0] = (New-Object System.Windows.Forms.KeyEventArgs([System.Windows.Forms.Keys]::Escape)).psobject.BaseObject
            [void]$onKeyForm.Invoke($f, $kaEsc)
            $script:ataStopOff = (-not $bStop.Enabled) -and -not (Test-CvWorkerStop -Context $ctx)
            [System.Windows.Forms.Application]::DoEvents()
            $script:ataVivo = (-not $f.IsDisposed)
            # Doble bufer: sin el, el refresco de cada segundo hace parpadear la lista. Se comprueba
            # la propiedad de verdad (es protegida, se lee por reflexion) y no solo que se llamara.
            $dbFlags = [System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic
            $script:dblBuf = [bool]([System.Windows.Forms.Control].GetProperty('DoubleBuffered', $dbFlags).GetValue($lv, $null))
            # Los AJUSTES (workers, ver consolas) ya no estan en la barra: viven en la pestana
            # 'Opciones', abajo con el resumen y el log.
            # Opciones: 'si el video recodificado engorda, quedarse con el original'. Es el valor de
            # PARTIDA de los jobs nuevos, asi que se guarda en el config al marcarlo.
            $bKp = @($f.Controls.Find('cvKeepOriginal', $true))
            $script:keepChk = $bKp.Count
            if ($bKp.Count -eq 1) {
                $script:keepAntes    = [bool]$bKp[0].Checked
                $bKp[0].Checked      = $true
                $script:keepGuardado = [bool](Read-CvConfigFile -Path $tmpCfg).encode.video.keepOriginalIfBigger
                $script:keepEnCtx    = [bool]$ctx.KeepOriginal
                $bKp[0].Checked      = $script:keepAntes
            }
            # La ayuda larga se ata al ANCHO DISPONIBLE (parte en varias lineas) en vez de llevar un
            # ancho fijo: con un ancho fijo se cortaba el texto y encima sobraba sitio a la derecha.
            # La pestana Opciones tiene que estar A LA VISTA para medirla: una pagina oculta no se
            # reparte el ancho de la ventana (se queda con el de diseno, 180 px).
            [void](Select-CvGuiTab -Tabs $tabs -Index (@($tabs.Tag.Texts).Count - 1))
            [System.Windows.Forms.Application]::DoEvents()
            $hKp = @($f.Controls.Find('cvKeepHelp', $true))
            if ($hKp.Count -eq 1) {
                $script:keepHelpMax  = [int]$hKp[0].MaximumSize.Width
                $script:keepHelpPan  = [int]$hKp[0].Parent.ClientSize.Width
                $script:keepHelpAlto = [int]$hKp[0].Height
                $script:keepHelpAuto = [bool]$hKp[0].AutoSize
            }
            [void](Select-CvGuiTab -Tabs $tabs -Index 0)   # se deja como estaba
            $script:defWork  = [int]$f.Controls.Find('cvWorkers', $true)[0].Value
            $script:optChk   = @($f.Controls.Find('cvShowConsoles', $true)).Count
            $script:consoleBtn = @($f.Controls.Find('cvPrepare', $true)).Count
            $script:dirBtns = @($f.Controls.Find('cvDirOriginal', $true)).Count + @($f.Controls.Find('cvDirConvertido', $true)).Count
            # Boton de TEMA: cambia claro/oscuro en caliente y lo deja guardado en el config.
            $bTh = @($f.Controls.Find('cvTheme', $true))
            $script:themeBtn = $bTh.Count
            if ($bTh.Count -eq 1) {
                $script:themeAntes = Get-CvGuiThemeName
                $bTh[0].PerformClick()
                $script:themeDespues = Get-CvGuiThemeName
                $script:themeGuardado = "$((Read-CvConfigFile -Path $tmpCfg).gui.theme)"
                # Y lo que de verdad importa: una ventana que se abra AHORA sale con el tema nuevo.
                $fNueva = New-Object System.Windows.Forms.Form
                [void](Set-CvGuiTheme -Form $fNueva)
                $script:themeHereda = ("$((Get-CvGuiPalette -Theme $script:themeDespues).Back)" -eq "$($fNueva.BackColor)")
                $fNueva.Dispose()
                $bTh[0].PerformClick()          # se deja como estaba
            }
            $f.Close()
        } catch {
            $script:guiErr = "$_"
            foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
        }
    })
    $t.Start()
    $opened = Show-CvConvertWindow -Context $ctx -Root $tmpRoot -CfgPath $tmpCfg -CfgName 'config.json'

    Assert-Eq   'Ventana sin excepciones'   '' $script:guiErr
    Assert-True 'Ventana: se abrio'         $opened
    Assert-Eq   'Ventana: una fila por video' 5 $script:rowCount
    Assert-Eq   'Ventana: una columna por entrada del catalogo' (Get-CvQueueColumns).Count $script:colCount
    Assert-Eq   'Ventana: bordes y audio a la vista' ((Get-CvQueueColumns | ForEach-Object { $_.Text }) -join '|') $script:colNames
    Assert-Eq   'Ventana: primer archivo'   'Serie_1x01' $script:firstName
    Assert-Eq   'Ventana: estados en orden' (@('done', 'working', 'queued', 'pending', 'stale' | ForEach-Object { Get-CvQueueStateText -State $_ }) -join ',') $script:states
    Assert-True 'Ventana: resumen con recuento' ($script:totals -match '5 archivo')
    # REGRESION: antes cada pulsacion con un worker VIVO abria otro grupo entero; ahora 'Iniciar'
    # solo completa hasta el maximo: con 1 de 2 se puede, con 1 de 1 no.
    Assert-True 'Ventana: Iniciar completa hasta el maximo' $script:canStart
    Assert-Eq   'Ventana: Iniciar apagado con el maximo en marcha' $false $script:canStartMax
    Assert-Eq   'Ventana: Iniciar sin seleccion'    'Iniciar' $script:startText
    # Opciones: la casilla del video original esta, arranca con lo que diga el config y al marcarla
    # se guarda (los jobs que se preparen despues nacen con ese valor).
    Assert-Eq   'Opciones: casilla del video original' 1 $script:keepChk
    Assert-Eq   'Opciones: arranca como el config'     $false $script:keepAntes
    Assert-True 'Opciones: al marcarla se guarda'      $script:keepGuardado
    Assert-True 'Opciones: y la ventana ya lo sabe'    $script:keepEnCtx
    Assert-True 'Opciones: la ayuda se ata al ancho disponible' ($script:keepHelpMax -gt 400 -and $script:keepHelpMax -le $script:keepHelpPan)
    Assert-True 'Opciones: y crece a lo alto lo que haga falta' ($script:keepHelpAuto -and $script:keepHelpAlto -gt 14)
    Assert-Eq   'Ventana: Iniciar con 1 elegido'    'Iniciar (1 elegidos)' $script:startTextSel
    Assert-True 'Menu: ofrece codificar lo elegido' ($script:menuItems -match 'Codificar solo este')
    Assert-True 'Menu: ofrece cortar solo esta codificacion' ($script:menuItems.Contains((Get-CvText -Key 'cola.acc.kill.1')))
    Assert-True 'Menu: ofrece ver el proceso' ($script:menuItems -match 'Ver el proceso|Ver lo que esta haciendo')
    Assert-True 'Ventana: botones de carpeta' ($script:dirBtns -eq 2)
    Assert-Eq   'Ventana: hay boton de tema'     1 $script:themeBtn
    Assert-True 'Tema: el boton lo cambia'       ($script:themeAntes -ne $script:themeDespues)
    Assert-Eq   'Tema: y lo guarda en el config' $script:themeDespues $script:themeGuardado
    Assert-True 'Tema: las ventanas que se abran despues lo usan' $script:themeHereda
    Assert-Eq   'Menu: Codificar solo estos, apagado con el maximo en marcha' $false $script:menuStart
    Assert-True 'Menu: Codificar solo estos, con hueco si' $script:menuStartHueco
    Assert-True 'Menu: sigue con lo demas'          ($script:menuItems -match 'Quitar de la cola' -and $script:menuItems -match 'Liberar el bloqueo')
    Assert-True 'Menu: ofrece reproducir el original'   ($script:menuItems -match 'Reproducir el ORIGINAL')
    Assert-True 'Menu: ofrece reproducir el convertido' ($script:menuItems -match 'Reproducir el CONVERTIDO')
    Assert-Eq   'Menu: el original siempre se puede ver' $true  $script:playIn1
    Assert-Eq   'Menu: sin salida, no hay convertido'    $false $script:playOut1
    Assert-Eq   'Menu: con el archivo hecho, si'         $true  $script:playOut2
    Assert-True 'Ventana: Parar activo (hay worker)' $script:canStop
    Assert-True 'Ventana: Cancelar activo'           $script:canKill
    Assert-True 'Barra: grupo del archivo marcado (Parar este, Quitar; sin rotulo)' $script:selGrp
    Assert-Eq   'Barra: con un Hecho marcado, nada que parar' $false $script:killOneDone
    Assert-Eq   'Barra: con el que se codifica, se puede parar' $true $script:killOneRun
    Assert-True 'Ventana: Preparar/editar activo sin seleccion' $script:canEdit
    Assert-True 'Ventana: lista logs de Convert'     ($script:logItems -ge 1)
    Assert-True 'Ventana: se pueden marcar varias filas' $script:multiSel
    Assert-True 'Ventana: la lista va con doble bufer (no parpadea)' $script:dblBuf
    # Con 8 columnas, lo que se comprueba es que la de progreso se queda con lo que sobra y nunca
    # por debajo de su minimo (el reparto exacto lo fija el caso siguiente).
    Assert-True 'Ventana: progreso no baja del minimo' ($script:progW -ge 220)
    Assert-Eq   'Ventana: pestanas en orden' 'Resumen del archivo|Log|Sesión' $script:tabNames
    Assert-Eq   'Ventana: arranca en el resumen'  'Resumen del archivo' $script:tabActive
    Assert-Eq   'Atajos: los botones del catalogo estan en la ventana' '' (@($script:ataFaltan) -join ', ')
Assert-True 'Barra: Configuracion y Herramientas (abren setup)' $script:setupBtns
    Assert-True 'Atajos: Ctrl+A marca todas las filas'  $script:ataTodas
    Assert-True 'Atajos: Ctrl+2 va a la pestana del log' $script:ataTabLog
    Assert-True 'Atajos: con Parar apagado, Esc no pregunta' $script:ataStopOff
    Assert-True 'Atajos: y Esc entonces no hace nada'   $script:ataVivo
    Assert-True 'Ventana: ofrece contar las lineas' $script:hasCount
    Assert-True 'Ventana: el divisor se puede arrastrar' $script:splitOk
    Assert-True 'Ventana: el resumen se lleva ~la mitad' ($script:splitFrac -ge 0.35 -and $script:splitFrac -le 0.7)
    Assert-True 'Ventana: el resumen se rellena'  ($script:sumText -match 'ARCHIVO :')
Assert-True 'Ventana: totales en trozos de color' $script:totParts
Assert-True 'Ventana: el resumen va por bloques (RichTextBox)' $script:sumRich
    Assert-Eq   'Ventana: progreso ocupa lo que sobra' (Get-CvQueueProgressWidth -ClientWidth $script:clientW -OtherWidths $script:otherW) $script:progW
    Assert-Eq   'Ventana: workers por defecto de config' 2 $script:defWork
    Assert-Eq   'Ventana: los ajustes siguen ahi' 1 $script:optChk
    # 'En consola' se quito: la ventana ya hace TODO lo que hacia esa via (incluida la deteccion de
    # audio adelantado), asi que el boton solo confundia.
    Assert-Eq   'Ventana: ya no hay boton de consola' 0 $script:consoleBtn
    Assert-True 'Ventana: el divisor se ve (franja ancha)' ($script:splitW -ge 8)
    Assert-True 'Ventana: el resumen lleva menu contextual' ($script:sumMenuItems -match 'cvSumCount')
    Assert-True 'Ventana: y deja copiarlo'                 ($script:sumMenuItems -match 'cvSumCopy')
    Assert-True 'Ventana: anuncia el boton derecho'        $script:hasHint

    # --------------------------------------------------------------------------------------------
    # Al cerrar se apunta como quedo (config gui.rememberLayout) y al volver a abrir se aplica: es
    # lo que evita recolocar la ventana y el divisor en cada arranque.
    $laySaved = Get-CvGuiLayout -Context $ctx -Key 'cola'
    Assert-True 'Ventana: al cerrar apunta como quedo' ($null -ne $laySaved -and [int]$laySaved.width -gt 0 -and [int]$laySaved.split -gt 0)
    # Por la Key de cada columna (ConvertTo-CvGuiColumnWidths), no como lista por posicion.
    $layKeys = @(if ($null -ne $laySaved -and $null -ne $laySaved.cols) { $laySaved.cols.PSObject.Properties | ForEach-Object { $_.Name } })
    Assert-Eq   'Ventana: apunta todas las columnas, por su Key' ((@(Get-CvQueueColumns | ForEach-Object { $_.Key }) | Sort-Object) -join ',') ((@($layKeys) | Sort-Object) -join ',')

    [void](Save-CvGuiLayout -Context $ctx -Key 'cola' -Layout ([ordered]@{
        width     = 1000
        height    = 700
        maximized = $false
        split     = 300
        # Por Key y en OTRO orden que el catalogo: cada ancho tiene que ir a SU columna.
        cols      = [ordered]@{
            eta     = 80
            prog    = 300
            file    = 400
            size    = 90
            quality = 105
            state   = 130
            borders = 55
            audio   = 150
            worker  = 70
        }
    }))
    $script:guiErr2 = ''
    $t2 = New-Object System.Windows.Forms.Timer
    $t2.Interval = 300
    $script:reWaits = 0
    $t2.Add_Tick({
        # Igual que arriba: se espera a que la ventana este montada (ver el comentario del primer
        # temporizador), no se da por hecho que a los X ms ya lo este.
        $fs2 = @([System.Windows.Forms.Application]::OpenForms)
        $sp2 = $(if ($fs2.Count -gt 0) { @($fs2[0].Controls.Find('cvSplit', $true)) } else { @() })
        if ($sp2.Count -eq 0) {
            $script:reWaits++
            if ($script:reWaits -gt 60) { $t2.Stop(); $script:guiErr2 = 'la ventana no llego a montarse'; $fs2 | ForEach-Object { $_.Close() } }
            return
        }
        $t2.Stop()
        try {
            $f2 = @([System.Windows.Forms.Application]::OpenForms)[0]
            $script:reW     = [int]$f2.Width
            $script:reH     = [int]$f2.Height
            $script:reSplit = [int]$f2.Controls.Find('cvSplit', $true)[0].SplitterDistance
            $script:reCol0  = [int]$f2.Controls.Find('cvQueue', $true)[0].Columns[[int](Get-CvGuiCatalogIndex -Items (Get-CvQueueColumns) -Key 'file')].Width
            $f2.Close()
        } catch {
            $script:guiErr2 = "$_"
            foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
        }
    })
    $t2.Start()
    [void](Show-CvConvertWindow -Context $ctx -Root $tmpRoot -CfgPath $tmpCfg -CfgName 'config.json')
    Assert-Eq   'Reapertura sin excepciones'     '' $script:guiErr2
    Assert-Eq   'Reapertura: mismo tamano'       '1000|700' (@($script:reW, $script:reH) -join '|')
    Assert-Eq   'Reapertura: mismo divisor'      300 $script:reSplit
    Assert-Eq   'Reapertura: mismos anchos de columna' 400 $script:reCol0

    # --------------------------------------------------------------------------------------------
    # Cerrar con workers vivos PREGUNTA (gui.confirmCloseWithWorkers). La cola sembrada tiene un
    # worker vivo -este proceso-, asi que al pedir el cierre sale el dialogo; un temporizador que se
    # repite lo busca por su .Name y pulsa 'Dejarlos en segundo plano'. Es la excepcion a la regla de
    # "nada modal en la bateria", y lleva contador: a los ~5 s se sale por las bravas antes que
    # dejarla colgada.
    $cfgAsk = Join-Path $tmpRoot 'config.ask.json'
    Set-Content -Path $cfgAsk -Value '{ "behavior": { "workers": 2 }, "gui": { "confirmCloseWithWorkers": true, "previewCropOnAsk": false } }' -Encoding UTF8
    $ctxAsk = New-CvContext -Root $tmpRoot -ConfigPath $cfgAsk
    $script:askSaw = $false
    $script:askBtn = 0
    $script:askTry = 0
    $t3 = New-Object System.Windows.Forms.Timer
    $t3.Interval = 500
    $t3.Add_Tick({
        $script:askTry++
        $dlg = @([System.Windows.Forms.Application]::OpenForms | Where-Object { $_.Name -eq 'cvCloseAsk' })
        if ($dlg.Count -gt 0) {
            $script:askSaw = $true
            $b = @($dlg[0].Controls.Find('cvCloseAsk_background', $true))
            $script:askBtn = @($dlg[0].Controls.Find('cvCloseAsk_kill', $true)).Count + $b.Count
            if ($b.Count -gt 0) { $t3.Stop(); $b[0].PerformClick(); return }
        }
        if ($script:askTry -gt 10) { $t3.Stop(); [System.Windows.Forms.Application]::Exit(); return }
        if ($dlg.Count -eq 0) {
            $main = @([System.Windows.Forms.Application]::OpenForms)
            if ($main.Count -gt 0) { $main[0].Close() }
        }
    })
    $t3.Start()
    [void](Show-CvConvertWindow -Context $ctxAsk -Root $tmpRoot -CfgPath $cfgAsk -CfgName 'config.ask.json')
    Assert-True 'Cierre: con workers vivos pregunta'  $script:askSaw
    Assert-Eq   'Cierre: el dialogo trae sus botones' 2 $script:askBtn
}

# ================================================================================================
# LA VENTANA DEL LOG DE UN WORKER, abierta de verdad. Es MODAL (como el resto de dialogos), asi que
# la bateria la cierra desde un temporizador, igual que hace con el dialogo del perfil.
Write-Host "`nGuiConvert - ventana del log (en marcha y ya terminado)" -ForegroundColor Cyan
if (-not $sta) {
    Write-Skip 'Ventana del log de worker' 'el host no es STA (usa -Sta)'
} elseif (-not (Initialize-CvGui)) {
    Write-Skip 'Ventana del log de worker' 'sin entorno grafico'
} else {
    $logW = Join-Path $ctx.Logs 'Convert_20260919_121212_4321.log'
    Set-Content -Path $logW -Encoding UTF8 -Value @(
        '[WORKER] CODIFICANDO: Serie_1x02'
        '   [VIDEO] - Una sola pasada (video+audio)...'
        '   [OK] - hecho'
    )
    $script:wlErr = ''
    $script:wlTry = 0
    $script:wlTxt = ''
    $script:wlHead = ''
    $tl = New-Object System.Windows.Forms.Timer
    $tl.Interval = 300
    $tl.Add_Tick({
        $script:wlTry++
        try {
            $w = @([System.Windows.Forms.Application]::OpenForms | Where-Object { $_.Name -eq 'cvWorkerLog' })
            if ($w.Count -eq 0) {
                if ($script:wlTry -gt 40) { $tl.Stop(); $script:wlErr = 'no se abrio la ventana' }
                return
            }
            $tl.Stop()
            $script:wlTxt  = "$($w[0].Controls.Find('cvWlText', $true)[0].Text)"
            $script:wlHead = "$($w[0].Controls.Find('cvWlHead', $true)[0].Text)"
            $w[0].Close()
        } catch {
            $tl.Stop()
            $script:wlErr = "$_"
            foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
        }
    })
    # --- Modo EN MARCHA: sigue el log del worker vivo (el de este proceso). La ventana usa el log
    # que publica el PROPIO worker en su estado (no el que se le pase), asi que se apunta ahi.
    Start-CvWorkerState -Context $ctx -Role 'worker' -LogPath $logW
    Set-CvWorkerFile -Context $ctx -File 'Serie_1x02'
    $tl.Start()
    [void](Show-CvWorkerLogWindow -Context $ctx -WorkerPid $PID -LogPath $logW -File 'Serie_1x02')
    Assert-Eq   'Log worker: sin excepciones' '' $script:wlErr
    Assert-True 'Log worker: ensena el log'   ($script:wlTxt -match 'Una sola pasada')
    Assert-True 'Log worker: dice de quien es' ($script:wlHead -match "#$PID")

    # --- Modo YA TERMINADO: se le pasa el tramo encontrado en los logs y no sigue nada.
    $hit = Find-CvFileLog -Context $ctx -Name 'Serie_1x02'
    Assert-True 'Log terminado: lo encuentra en logs' ([bool]$hit.Found)
    Assert-True 'Log terminado: es su tramo'          ($hit.Text -match 'Una sola pasada')
    $script:wlTry = 0
    $script:wlErr = ''
    $tl.Start()
    [void](Show-CvWorkerLogWindow -Context $ctx -File 'Serie_1x02' -LogPath $hit.Path -Text $hit.Text)
    Assert-Eq   'Log terminado: sin excepciones' '' $script:wlErr
    Assert-True 'Log terminado: ensena el tramo' ($script:wlTxt -match 'Una sola pasada')
    Assert-True 'Log terminado: lo dice en la cabecera' ($script:wlHead -eq (Get-CvText -Key 'logworker.asiquedo.de' -Values @('Serie_1x02', [IO.Path]::GetFileName($hit.Path))))
    Remove-Item -LiteralPath $logW -Force -ErrorAction SilentlyContinue
}

# ================================================================================================
Write-Host "`nBordes de un archivo YA CONVERTIDO (necesita ffmpeg)" -ForegroundColor Cyan
# Un archivo hecho no tiene job, asi que la columna 'Bordes' solo puede salir de comparar el original
# con la salida. Se monta de verdad: se copia una fixture como origen y se genera la salida con
# ffmpeg RECORTANDOLE las barras; la cola tiene que decir '[x]'.
$toolsB = Connect-Tools -Dir (Join-Path $tmpRoot 'tools') -Target (Join-Path $Root 'tools')
$ctxB = New-CvContext -Root $tmpRoot -ConfigPath $tmpCfg   # recontextualiza con tools\ ya enlazado
$fixB = Join-Path $Root 'test\video-1080p-basico.mp4'
if (-not ($toolsB -and (Test-Path -LiteralPath $fixB) -and (Test-Path -LiteralPath "$($ctxB.FFmpeg)"))) {
    Write-Skip 'Bordes de un convertido' 'sin ffmpeg instalado o sin la fixture'
} else {
    # 'Serie_3x01': se le quitaron barras (1920x1080 -> 1920x800). 'Serie_3x02': misma proporcion.
    Copy-Item -LiteralPath $fixB -Destination (Join-Path $ctxB.Original 'Serie_3x01.mp4') -Force
    Copy-Item -LiteralPath $fixB -Destination (Join-Path $ctxB.Original 'Serie_3x02.mp4') -Force
    $outCrop = Join-Path $ctxB.Convertido ("Serie_3x01_fix.{0}" -f $ctxB.OutExt)
    $outIgual = Join-Path $ctxB.Convertido ("Serie_3x02_fix.{0}" -f $ctxB.OutExt)
    & "$($ctxB.FFmpeg)" -v quiet -y -i $fixB -t 1 -vf 'crop=1920:800' -c:v libx264 -preset ultrafast -an $outCrop 2>&1 | Out-Null
    & "$($ctxB.FFmpeg)" -v quiet -y -i $fixB -t 1 -c:v libx264 -preset ultrafast -an $outIgual 2>&1 | Out-Null
    if (-not (Test-Path -LiteralPath $outCrop) -or -not (Test-Path -LiteralPath $outIgual)) {
        Write-Skip 'Bordes de un convertido' 'ffmpeg no pudo generar las salidas'
    } else {
        # Con presupuesto 0 no se analiza nada: la celda se queda como estaba (en blanco).
        $sin = @(Get-CvQueueStatus -Context $ctxB -DoneProbe 0) | Where-Object { $_.Name -eq 'Serie_3x01' }
        Assert-Eq   'Bordes hechos: sin presupuesto no se deduce' '' "$($sin.BorderGuess)"
        # La regla de cuando se puede analizar: con la cola en marcha, nunca.
        Assert-Eq   'Bordes hechos: con workers no se analiza' 0 (Get-CvQueueDoneProbeBudget -Configured 2 -LiveWorkers 1)
        Assert-Eq   'Bordes hechos: parada, lo que diga el config' 2 (Get-CvQueueDoneProbeBudget -Configured 2 -LiveWorkers 0)
        Assert-Eq   'Bordes hechos: desactivado es desactivado' 0 (Get-CvQueueDoneProbeBudget -Configured 0 -LiveWorkers 0)
        # Con presupuesto, se analizan (dos por vuelta, asi que se dan las vueltas que hagan falta).
        $fin = $null
        for ($v = 0; $v -lt 6; $v++) {
            $rr = @(Get-CvQueueStatus -Context $ctxB -DoneProbe 2)
            $fin = @{
                Crop  = "$((@($rr | Where-Object { $_.Name -eq 'Serie_3x01' })[0]).BorderGuess)"
                Igual = "$((@($rr | Where-Object { $_.Name -eq 'Serie_3x02' })[0]).BorderGuess)"
            }
            if ($fin.Crop -ne '' -and $fin.Igual -ne '') { break }
        }
        Assert-Eq   'Bordes hechos: al recortado le sale [x]'  '[x]' $fin.Crop
        Assert-Eq   'Bordes hechos: al que no, [ ]'            '[ ]' $fin.Igual
        # La CALIDAD de un hecho sale de los mismos dos tamanos: quitarle las barras no la baja.
        $rq = @(@(Get-CvQueueStatus -Context $ctxB -DoneProbe 0) | Where-Object { $_.Name -eq 'Serie_3x01' })[0]
        Assert-Eq   'Calidad hecho: original y salida'  '1080p|1080p' ("{0}|{1}" -f $rq.Quality, $rq.QualityOut)
        # Y la de un original sin job, con su ffprobe (cacheado y guardado como el de los bordes).
        $sv = Get-CvSourceVideoPeek -Context $ctxB -Path (Join-Path $ctxB.Original 'Serie_3x02.mp4')
        Assert-Eq   'Calidad original: su tamano'       '1920x1080' ("{0}x{1}" -f $sv.Width, $sv.Height)
        [void](Save-CvSourceVideoCache -Context $ctxB)
        [void](Clear-CvSourceVideoCache)
        Assert-Eq   'Calidad original: vaciada, no hay nada' $null (Get-CvSourceVideoPeek -Context $ctxB -Path (Join-Path $ctxB.Original 'Serie_3x02.mp4') -CachedOnly)
        [void](Import-CvSourceVideoCache -Context $ctxB)
        $sv2 = Get-CvSourceVideoPeek -Context $ctxB -Path (Join-Path $ctxB.Original 'Serie_3x02.mp4') -CachedOnly
        Assert-Eq   'Calidad original: vuelve del fichero' '1920x1080' ("{0}x{1}" -f $sv2.Width, $sv2.Height)
        # La cache SOBREVIVE al cierre: se guarda, se vacia la de memoria y tiene que volver del
        # fichero sin sondar nada (con presupuesto 0).
        Assert-True 'Bordes hechos: se guardan en disco' ((Save-CvDoneBorderCache -Context $ctxB) -ge 2)
        [void](Clear-CvDoneBorderCache)
        $traCero = @(Get-CvQueueStatus -Context $ctxB -DoneProbe 0) | Where-Object { $_.Name -eq 'Serie_3x01' }
        Assert-Eq   'Bordes hechos: vaciada la memoria, no hay nada' '' "$($traCero.BorderGuess)"
        [void](Import-CvDoneBorderCache -Context $ctxB)
        $traDisco = @(Get-CvQueueStatus -Context $ctxB -DoneProbe 0) | Where-Object { $_.Name -eq 'Serie_3x01' }
        Assert-Eq   'Bordes hechos: vuelve del disco sin sondar' '[x]' "$($traDisco.BorderGuess)"
        # Y al guardar se tira lo que ya no existe (aqui, la salida borrada).
        $antes = @(Get-CvGuiLayout -Context $ctxB -Key 'colaBordes').Count
        Remove-Item -LiteralPath $outIgual -Force
        [void](Save-CvDoneBorderCache -Context $ctxB)
        $despues = @(Get-CvGuiLayout -Context $ctxB -Key 'colaBordes').Count
        Assert-Eq   'Bordes hechos: la cache se limpia sola' ($antes - 1) $despues
        & "$($ctxB.FFmpeg)" -v quiet -y -i $fixB -t 1 -c:v libx264 -preset ultrafast -an $outIgual 2>&1 | Out-Null
        # Y la fila ya formateada lo ensena en su columna.
        $filaC = @(Format-CvQueueRow -Row (@(Get-CvQueueStatus -Context $ctxB -DoneProbe 0) | Where-Object { $_.Name -eq 'Serie_3x01' })[0])
        Assert-Eq   'Bordes hechos: en la columna de la lista' '[x]' $filaC[(Get-QCol 'borders')]
        # Lo analizado se CACHEA: una segunda vuelta no vuelve a lanzar ffprobe (y por eso sale
        # relleno aunque el presupuesto sea 0).
        $t0 = [Diagnostics.Stopwatch]::StartNew()
        [void](@(Get-CvQueueStatus -Context $ctxB -DoneProbe 2))
        $t0.Stop()
        Assert-True 'Bordes hechos: la segunda vuelta no re-analiza' ($t0.ElapsedMilliseconds -lt 900)
    }
    Remove-Item -LiteralPath (Join-Path $ctxB.Original 'Serie_3x01.mp4') -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $ctxB.Original 'Serie_3x02.mp4') -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $outCrop -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $outIgual -Force -ErrorAction SilentlyContinue
}

# ================================================================================================
Write-Host "`nJobCore + editor de jobs (necesita ffprobe)" -ForegroundColor Cyan
# Estos casos trabajan con un video DE VERDAD (una fixture del repo), asi que necesitan las
# herramientas: se enlaza tools\ del proyecto en el root temporal. Sin ffprobe se saltan.
$fixture = Join-Path $Root 'test\audio-y-subs-multiidioma.mkv'
$toolsOk = $(if ($toolsB) { $true } else { Connect-Tools -Dir (Join-Path $tmpRoot 'tools') -Target (Join-Path $Root 'tools') })
$ctxJob = New-CvContext -Root $tmpRoot -ConfigPath $tmpCfg      # recontextualiza con tools\ ya enlazado
$jobInfo = $null
$jobFile = ''
if ($toolsOk -and (Test-Path -LiteralPath $fixture) -and (Test-Path -LiteralPath "$($ctxJob.FFprobe)")) {
    Copy-Item -LiteralPath $fixture -Destination (Join-Path $ctxJob.Original 'Serie_2x01.mkv') -Force
    $jobFile = Join-Path $ctxJob.Original 'Serie_2x01.mkv'
    $jobInfo = Get-MediaInfo -Context $ctxJob -File $jobFile
}
if ($null -eq $jobInfo) {
    Write-Skip 'JobCore y editor de jobs' 'sin ffprobe instalado o sin la fixture'
} else {
    # --- Opciones que se ofrecen (salen de las mismas funciones que decide la consola) ---
    $vOpts = @(Get-CvJobVideoOptions    -Context $ctxJob -Info $jobInfo)
    $aOpts = @(Get-CvJobAudioOptions    -Context $ctxJob -Info $jobInfo)
    $sOpts = @(Get-CvJobSubtitleOptions -Context $ctxJob -Info $jobInfo)
    Assert-Eq   'Video: una pista'          1 $vOpts.Count
    Assert-True 'Video: la primera es la auto' $vOpts[0].Auto
    Assert-Eq   'Audio: tres pistas'        3 $aOpts.Count
    Assert-Eq   'Audio: una preferida (spa)' 1 @($aOpts | Where-Object { $_.Preferred }).Count
    Assert-Eq   'Audio: una auto'           1 @($aOpts | Where-Object { $_.Auto }).Count
    Assert-Eq   'Audio: la auto es la spa'  'spa' (@($aOpts | Where-Object { $_.Auto })[0].Lang)
    Assert-Eq   'Audio: posiciones 0..N'    '0,1,2' ((@($aOpts | ForEach-Object { $_.Pos })) -join ',')
    Assert-Eq   'Subs: cuatro pistas'       4 $sOpts.Count
    # Posicion 0-based entre las de SUBTITULO: es lo que necesita ffplay para reproducir con una
    # concreta ('-sst s:N'), la unica forma de ver un subtitulo de IMAGEN (PGS), que no tiene texto.
    Assert-Eq   'Subs: posiciones 0..N'     '0,1,2,3' ((@($sOpts | ForEach-Object { $_.Pos })) -join ',')
    Assert-True 'Subs: los subrip son texto' (@($sOpts | Where-Object { -not $_.IsText }).Count -eq 0)
    Assert-Eq   'Subs: dos se conservarian' 2 @($sOpts | Where-Object { $_.Auto }).Count
    Assert-Eq   'Subs: uno es el forzado'   1 @($sOpts | Where-Object { $_.AutoForced }).Count
    Assert-True 'Subs: el forzado es el corto' ((@($sOpts | Where-Object { $_.AutoForced })[0].Cues) -lt (@($sOpts | Where-Object { $_.Auto -and -not $_.AutoForced })[0].Cues))

    # --- Borrador automatico (lo que se elegiria solo, sin preguntar ni escanear) ---
    $prof  = New-CvProfile -VideoEncoder 'libx265' -Crf 30 -AudioEncoder 'aac_coder' -AudioBitrate '128k'
    $draft = New-CvJobDraft -Context $ctxJob -Prof $prof -Info $jobInfo -File $jobFile
    Assert-Eq   'Borrador: nombre'        'Serie_2x01' $draft.Name
    Assert-Eq   'Borrador: no es copy'    $false $draft.VideoSkip
    Assert-Eq   'Borrador: una pista de audio' 1 @($draft.Audio).Count
    Assert-Eq   'Borrador: audio spa'     'spa' $draft.Audio[0].Lang
    Assert-True 'Borrador: audio predeterminado' $draft.Audio[0].Default
    Assert-Eq   'Borrador: dos subtitulos' 2 @($draft.Subtitles).Count
    Assert-True 'Borrador: el forzado va primero' $draft.Subtitles[0].Forced
    Assert-True 'Borrador: valido'        (Test-CvJobDraft -Draft $draft).Ok

    # --- Filas de las tablas (puro: cruzar opciones con lo elegido) ---
    $aRows = @(Get-CvJobAudioRows -Options $aOpts -Tracks $draft.Audio)
    Assert-Eq   'Filas audio: una por pista' 3 $aRows.Count
    Assert-Eq   'Filas audio: una marcada'   1 @($aRows | Where-Object { $_.Keep }).Count
    Assert-Eq   'Filas audio: la marcada es la predeterminada' 1 @($aRows | Where-Object { $_.Default }).Count
    Assert-True 'Filas audio: sin medir, Start vacio' (@($aRows | Where-Object { $null -ne $_.Start }).Count -eq 0)
    # 'Empieza (s)' es de CADA pista, este marcada o no y sea del idioma que sea.
    $aStarts = @{}
    $sIx = 0
    foreach ($o in @($aOpts)) { $aStarts[[int]$o.Index] = [double](14.9 * $sIx); $sIx++ }
    $aRowsS = @(Get-CvJobAudioRows -Options $aOpts -Tracks $draft.Audio -Starts $aStarts)
    Assert-True 'Filas audio: Start en todas las pistas' (@($aRowsS | Where-Object { $null -eq $_.Start }).Count -eq 0)
    $aNoM = @($aRowsS | Where-Object { -not $_.Keep })[0]
    Assert-Eq   'Filas audio: Start de una NO marcada'   ([double]$aStarts[[int]$aNoM.Index]) ([double]$aNoM.Start)
    Assert-Eq   'Filas audio: el Start no toca el Sync'  0.0 ([double]@($aRowsS | Where-Object { $_.Keep })[0].Sync)
    Assert-True 'Columnas audio: Empieza junto a Sync'   ((Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'start') -eq ((Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'sync') - 1))
    $sRows = @(Get-CvJobSubRows -Options $sOpts -Selected $draft.Subtitles)
    Assert-Eq   'Filas subs: una por pista'  4 $sRows.Count
    Assert-Eq   'Filas subs: dos marcadas'   2 @($sRows | Where-Object { $_.Keep }).Count

    # Marcar una segunda pista de audio y hacerla predeterminada: la predeterminada va PRIMERO.
    $eng = @($aRows | Where-Object { $_.Lang -eq 'eng' })[0]
    $eng.Keep = $true
    $eng.Default = $true
    foreach ($r in @($aRows | Where-Object { $_.Lang -ne 'eng' })) { $r.Default = $false }
    $d2 = ConvertTo-CvJobDraftFromRows -Draft $draft -AudioRows $aRows -SubRows $sRows
    Assert-Eq   'Rehecho: dos pistas de audio' 2 @($d2.Audio).Count
    Assert-Eq   'Rehecho: la predeterminada va primero' 'eng' $d2.Audio[0].Lang
    Assert-True 'Rehecho: solo una predeterminada' (@($d2.Audio | Where-Object { $_.Default }).Count -eq 1)
    Assert-True 'Rehecho: sigue siendo valido'     (Test-CvJobDraft -Draft $d2).Ok

    # --- Guardar y releer: el job escrito tiene la forma de siempre ---
    $recJob = Save-CvJobDraft -Context $ctxJob -Draft $d2 -Info $jobInfo
    Assert-True 'Guardado: existe el .job.json' (Test-CvJob -Context $ctxJob -Name 'Serie_2x01')
    Assert-Eq   'Guardado: claves' 'file|profile|ffmpegVersion|aacgainVersion|video|audio|subtitles|subtitleCues' (@($recJob.Keys) -join '|')
    $reread = Read-CvJobDraft -Context $ctxJob -Name 'Serie_2x01'
    Assert-Eq   'Releido: dos pistas'  2 @($reread.Audio).Count
    Assert-Eq   'Releido: idioma de la primera' 'eng' $reread.Audio[0].Lang
    Assert-Eq   'Releido: dos subtitulos' 2 @($reread.Subtitles).Count
    Assert-Eq   'Releido: encoder del perfil' 'libx265' "$($reread.Prof.VideoEncoder)"
    # Y la cola lo ve ya como preparado (es el efecto que se busca al prepararlo desde la ventana).
    $rowJob = @(Get-CvQueueStatus -Context $ctxJob) | Where-Object { $_.Name -eq 'Serie_2x01' }
    Assert-Eq   'La cola lo ve en cola' 'queued' $rowJob.State
    Remove-CvJob -Context $ctxJob -Name 'Serie_2x01'

    # --- AUTODISCOVER: lo que la consola resolveria sola y lo que preguntaria ---
    # Perfil que copia el video: sin recodificar no hay deteccion de bordes, asi que el plan sale al
    # instante y es determinista (el caso 'todo automatico').
    $profCopy = New-CvProfile -VideoEncoder 'copy' -AudioEncoder 'copy'
    $planAuto = Get-CvJobAutoPlan -Context $ctxJob -Prof $profCopy -Info $jobInfo -File $jobFile
    Assert-Eq   'Plan: no necesita intervencion' $false $planAuto.Manual
    Assert-Eq   'Plan: sin motivos'          0     @($planAuto.Reasons).Count
    Assert-True 'Plan: trae borrador'        ($null -ne $planAuto.Draft)
    Assert-Eq   'Plan: sin recorte'          ''    "$($planAuto.Draft.Crop)"
    # Los pasos se publican para que la UI diga por donde va (si no, parece colgada).
    $script:steps = @()
    [void](Get-CvJobAutoPlan -Context $ctxJob -Prof $profCopy -Info $jobInfo -File $jobFile -OnStep { param($t) $script:steps += $t })
    Assert-True 'Plan: informa de los pasos'  (@($script:steps).Count -ge 1)

    # Un archivo con DOS pistas en el idioma preferido: eso la consola lo pregunta, y aqui se anota.
    $fx2 = Join-Path $Root 'test\audio-espanol-estereo-y-51.mkv'
    if (Test-Path -LiteralPath $fx2) {
        Copy-Item -LiteralPath $fx2 -Destination (Join-Path $ctxJob.Original 'Serie_2x02.mkv') -Force
        $info2 = Get-MediaInfo -Context $ctxJob -File (Join-Path $ctxJob.Original 'Serie_2x02.mkv')
        $plan2 = Get-CvJobAutoPlan -Context $ctxJob -Prof $profCopy -Info $info2 -File (Join-Path $ctxJob.Original 'Serie_2x02.mkv')
        Assert-True 'Plan: varias pistas del idioma -> preguntar' $plan2.Manual
        Assert-True 'Plan: lo explica'  ((@($plan2.Reasons) -join ' ') -match 'idioma preferido')
    } else {
        Write-Skip 'Plan con varias pistas del idioma' 'falta la fixture'
    }

    # --- RESUMEN de lo que se le va a hacer al archivo (sale del job, instantaneo) ---
    [void](Save-CvJobDraft -Context $ctxJob -Draft $d2 -Info $jobInfo)
    $sum = @(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01')
    $sumTxt = ($sum -join "`n")
    Assert-True 'Resumen: nombra el archivo'    ($sumTxt -match 'ARCHIVO : Serie_2x01')
    Assert-True 'Resumen: dice el perfil'       ($sumTxt -match 'PERFIL  :')
    $etVideo = (Get-CvText -Key 'sum.video' -Values @('')).TrimEnd()
    Assert-True 'Resumen: dice que hace el video' ($sumTxt.Contains($etVideo))
    Assert-True 'Resumen: cuenta las pistas de audio' ($sumTxt -match 'AUDIO   : 2 pista')
    # El '*' delante del [x] es lo que marca la pista PREDETERMINADA (antes era una palabra al final).
    Assert-True 'Resumen: marca la predeterminada'    ($sumTxt -match '\*\[x\] \[\d+\] eng')
    Assert-True 'Resumen: la default ya no es texto'  (-not ($sumTxt -match 'PREDETERMINAD'))
    Assert-True 'Resumen: lista los subtitulos' ($sumTxt -match 'SUBS    : 2')
    Assert-True 'Resumen: dice cual es forzado' ($sumTxt -match 'forzado')
    Assert-True 'Resumen: no repite la ruta de salida' (-not ($sumTxt -match 'SALIDA'))
    # Con -Info se ensenan TODAS las pistas del archivo, marcando las que se conservan y las que no,
    # y se anaden canales y numero de lineas (del tag, sin demultiplexar).
    $sumInfo = (@(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01' -Info $jobInfo) -join "`n")
    Assert-True 'Resumen: con Info da canales'  ($sumInfo -match '\dch')
    Assert-True 'Resumen: cuenta todas las de audio' ($sumInfo -match 'AUDIO   : 3 pista\(s\) en el archivo, se conservan 2')
    Assert-True 'Resumen: cuenta todos los subs'     ($sumInfo -match 'SUBS    : 4 pista\(s\) en el archivo, se conservan 2')
    Assert-Eq   'Resumen: marca 2 audios como conservados' 2 (@(($sumInfo -split "`n") | Where-Object { $_ -match '^\s+\*?\[x\] \[\d+\] (spa|eng|fra)\s+\dch' }).Count)
    Assert-Eq   'Resumen: y 1 descartado'                 1 (@(($sumInfo -split "`n") | Where-Object { $_ -match '^\s+\[ \] \[\d+\] (spa|eng|fra)\s+\dch' }).Count)
    Assert-True 'Resumen: dice cual es forzado en origen'  ($sumInfo -match 'forzado en origen')
    # Informacion del ORIGEN (resolucion, codec, bits, fps, duracion) y calidad de cada pista de audio.
    # El video se pinta como el audio y los subtitulos: cabecera + una linea por pista del archivo.
    Assert-True 'Resumen: cuenta las de video'  ($sumInfo -match ([regex]::Escape($etVideo) + '\s*\d+'))
    Assert-True 'Resumen: describe el origen'   ($sumInfo -match '\*\[x\] \[\d+\] \d+x\d+')
    Assert-True 'Resumen: dice los fps'         ($sumInfo -match 'fps')
    Assert-True 'Resumen: dice la duracion'     ($sumInfo -match 'dura \d')
    Assert-True 'Resumen: audio con frecuencia' ($sumInfo -match 'kHz')
    Assert-True 'Resumen: audio con canales'    ($sumInfo -match 'stereo|mono|5\.1')
    # La version de ffmpeg ya no se ensena: sobra para decidir que hacer con el archivo.
    Assert-Eq   'Resumen: sin linea de ffmpeg'  $false ($sumInfo -match 'FFMPEG')
    # Y las lineas de las pistas DESCARTADAS tambien salen (el job las guarda todas).
    $dTodas = New-CvJobDraft -Context $ctxJob -Prof $profCopy -Info $jobInfo -File $jobFile
    [void](Save-CvJobDraft -Context $ctxJob -Draft $dTodas -Info $jobInfo)
    $sumTodas = (@(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01' -Info $jobInfo) -join "`n")
    $palLineas = [regex]::Escape(((Get-CvText -Key 'sum.lineas' -Values @('')).Trim()))
    Assert-True 'Resumen: lineas tambien en las descartadas' (@(($sumTodas -split "`n") | Where-Object { $_ -match ('^\s+\[ \] .*\d+ ' + $palLineas) }).Count -ge 1)
    # El nÂº de LINEAS: el job preparado por la ventana ya lo trae contado (la tabla del editor lo
    # necesita), asi que el resumen lo ensena sin volver a leer el fichero -que es lo lento-.
    $dCues = New-CvJobDraft -Context $ctxJob -Prof $profCopy -Info $jobInfo -File $jobFile
    [void](Save-CvJobDraft -Context $ctxJob -Draft $dCues -Info $jobInfo)
    $jobCues = Read-CvJob -Context $ctxJob -Name 'Serie_2x01'
    Assert-True 'Job: guarda las lineas de cada subtitulo' (@($jobCues.subtitles | Where-Object { [int]$_.Cues -gt 0 }).Count -ge 1)
    Assert-True 'Resumen: ensena las lineas del job'       ((@(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01' -Info $jobInfo) -join ' ') -match ('\d+ ' + $palLineas))
    # Y un recuento pasado a mano manda sobre todo lo demas.
    $conMano = (@(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01' -Info $jobInfo -CueCounts @{ 4 = 4242 }) -join ' ')
    Assert-True 'Resumen: respeta el recuento dado'        ($conMano -match ('4242 ' + $palLineas))
    # El nÂº de lineas sale del JOB (el editor ya lo conto para su tabla) o del tag NUMBER_OF_FRAMES;
    # nunca se demultiplexa aqui para averiguarlo. Este job viene del editor, asi que lo trae.
    Assert-True 'Resumen: ensena las lineas'          ($sumInfo -match ('\d+ ' + [regex]::Escape(((Get-CvText -Key 'sum.lineas' -Values @('')).Trim()))))
    # Y con un job que NO las trae (el camino de consola no las guarda) y sin tag, no se inventa nada.
    $sinCues = @($sOpts | Where-Object { $_.Auto } | ForEach-Object { ConvertTo-SubSel $_.Stream -Forced $false -Default $false -Action $_.Action })
    $recSin = ConvertTo-CvJobRecord -Context $ctxJob -File $jobFile -Prof $profCopy -Info $jobInfo -VideoIndex 0 -Subtitles $sinCues `
        -AudioTracks @([pscustomobject]@{ Index = 1; Is51 = $false; Sync = 0; Lang = 'spa'; Default = $true })
    Write-CvJob -Context $ctxJob -Name 'Serie_2x01' -Job $recSin
    Assert-Eq   'Resumen: sin recuento no inventa'    $false ((@(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01' -Info $jobInfo) -join ' ') -match '\d+ lineas')
    # Sin job, lo dice y no revienta.
    Assert-True 'Resumen: sin job lo explica'   ((@(Get-CvJobSummaryLines -Context $ctxJob -Name 'no-existe') -join ' ') -match 'Sin preparar')
    # POR BLOQUES (fase A3): -WithKind da las MISMAS lineas, cada una con lo que es. La ventana pinta
    # con eso; si alguna se perdiera o cambiara, el resumen ensenaria menos de lo que ensenaba.
    $sumPlano = @(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01' -Info $jobInfo)
    $sumTipos = @(Get-CvJobSummaryLines -Context $ctxJob -Name 'Serie_2x01' -Info $jobInfo -WithKind)
    Assert-Eq   'Bloques: las mismas lineas'          ($sumPlano -join '|') (@($sumTipos | ForEach-Object { $_.Text }) -join '|')
    Assert-Eq   'Bloques: empieza por el archivo'     'title' "$($sumTipos[0].Kind)"
    Assert-Eq   'Bloques: tres cabeceras'             3 @($sumTipos | Where-Object { $_.Kind -eq 'head' }).Count
    Assert-True 'Bloques: pistas que se quedan'       (@($sumTipos | Where-Object { $_.Kind -eq 'keep' }).Count -gt 0)
    Assert-True 'Bloques: y las que no'               (@($sumTipos | Where-Object { $_.Kind -eq 'drop' }).Count -gt 0)
    Assert-True 'Bloques: lo que queda'               (@($sumTipos | Where-Object { $_.Kind -eq 'result' }).Count -gt 0)
    Assert-True 'Bloques: [x] es keep, [ ] es drop'   (@($sumTipos | Where-Object { ($_.Kind -eq 'keep' -and $_.Text -match '^\s+.\[ \]') -or ($_.Kind -eq 'drop' -and $_.Text -match '^\s+.\[x\]') }).Count -eq 0)
    Assert-Eq   'Bloques: sin job, una linea'         'meta' "$(@(Get-CvJobSummaryLines -Context $ctxJob -Name 'no-existe' -WithKind)[0].Kind)"
    # Y el pintado: cada linea donde dice que esta, y un hueco antes de cada cabecera (nada mas).
    $runs = Get-CvGuiSummaryRuns -Lines $sumTipos
    $runsOk = $true
    for ($ri = 0; $ri -lt $sumTipos.Count; $ri++) {
        $ru = @($runs.Runs)[$ri]
        if ($runs.Text.Substring($ru.Start, $ru.Length) -cne "$($sumTipos[$ri].Text)") { $runsOk = $false }
    }
    Assert-True 'Bloques: cada linea en su sitio'     $runsOk
    Assert-Eq   'Bloques: solo se anaden los huecos'  ($sumTipos.Count + 3) @($runs.Text -split "`n").Count
    Assert-True 'Bloques: cabecera en negrita'        ([bool](@($runs.Runs | Where-Object { $_.Kind -eq 'head' })[0].Bold))
    Assert-Eq   'Bloques: lo descartado, atenuado'    'muted' "$(@($runs.Runs | Where-Object { $_.Kind -eq 'drop' })[0].Role)"
    Remove-CvJob -Context $ctxJob -Name 'Serie_2x01'

    # --- La VENTANA del editor, dirigida sin raton ---
    if (-not $sta) {
        Write-Skip 'Ventana del editor de jobs' 'el host no es STA (usa -Sta)'
    } elseif (-not (Initialize-CvGui)) {
        Write-Skip 'Ventana del editor de jobs' 'sin entorno grafico'
    } else {
        $tj = New-Object System.Windows.Forms.Timer
        # La ventana se abre ANTES de analizar (para que no parezca colgada), asi que hay que ESPERAR
        # a que este lista en vez de actuar a ciegas tras un tiempo fijo: se sondea hasta que la tabla
        # de audio tiene filas. Sin esto, la bateria tocaba una ventana todavia vacia.
        $tj.Interval = 300
        $script:jobErr = ''
        $script:jobWaits = 0
        $script:jobAskedProfile = $false
        $tj.Add_Tick({
            try {
                $f    = @([System.Windows.Forms.Application]::OpenForms)[0]
                # Job NUEVO: primero sale el dialogo del PERFIL (no se elige por nuestra cuenta).
                $pl = $f.Controls.Find('cvProfList', $true)
                if ($pl.Count -gt 0) {
                    $script:jobAskedProfile = $true
                    $pl[0].SelectedIndex = 0          # el primero del catalogo (copy): rapido y estable
                    $f.Controls.Find('cvProfOk', $true)[0].PerformClick()
                    return
                }
                $lvChk = $f.Controls.Find('cvJobAudio', $true)[0]
                if ($null -eq $lvChk -or $lvChk.Items.Count -eq 0) {
                    $script:jobWaits++
                    if ($script:jobWaits -gt 100) { $tj.Stop(); $script:jobErr = 'la ventana no llego a cargar'; $f.Close() }
                    return
                }
                $tj.Stop()
                $lvAu = $f.Controls.Find('cvJobAudio',   $true)[0]
                $lvSu = $f.Controls.Find('cvJobSubs',    $true)[0]
                $script:jobHasSubPlay = ($f.Controls.Find('cvJobSubPlay', $true).Count -eq 1)
                # El formulario se dibuja desde los CATALOGOS: si uno nombra un control, la ventana
                # tiene que tenerlo, y uno solo. Es lo que sujeta el layout por catalogo -un nombre
                # mal escrito en el catalogo no da error, deja un $null que revienta al pulsar-.
                $script:jobFaltan = @()
                $catNames = @()
                foreach ($c in (Expand-CatalogCells -Rows (Get-CvJobVideoRows))) { $catNames += "$($c.Name)" }
                foreach ($i in (Get-CvJobAudioBarItems)) { $catNames += "$($i.Name)" }
                foreach ($i in (Get-CvJobSubBarItems))   { $catNames += "$($i.Name)" }
                foreach ($n in @($catNames | Where-Object { $_ -ne '' })) {
                    if ($f.Controls.Find($n, $true).Count -ne 1) { $script:jobFaltan += $n }
                }
                $cmbP = $f.Controls.Find('cvJobProfile', $true)[0]
                $txL  = $f.Controls.Find('cvJobAudioLang', $true)[0]
                $bDf  = $f.Controls.Find('cvJobAudioDefault', $true)[0]
                $bSv  = $f.Controls.Find('cvJobSave',    $true)[0]
                $script:jobAudioRows = $lvAu.Items.Count
                $script:jobSubRows   = $lvSu.Items.Count
                $script:jobChecked   = @($lvAu.Items | Where-Object { $_.Checked }).Count
                $script:jobProfs     = $cmbP.Items.Count
                # El escaneo de bordes arranca con lo que diga la configuracion, y se puede cambiar
                # para este archivo sin tocarla (en consola se preguntaba; la ventana no dejaba).
                $script:jobScan = '{0}/{1}/{2}' -f `
                    $f.Controls.Find('cvJobScanStart',   $true)[0].Text, `
                    $f.Controls.Find('cvJobScanDur',     $true)[0].Text, `
                    $f.Controls.Find('cvJobScanSamples', $true)[0].Text
                # El original se puede ver SIEMPRE (aqui el perfil es copy, asi que no hay recorte
                # que ver: ese boton se apaga y el del original no).
                $script:jobOrigOn = [bool]$f.Controls.Find('cvJobVideoOrig',   $true)[0].Enabled
                $script:jobCropOn = [bool]$f.Controls.Find('cvJobCropPreview', $true)[0].Enabled
                # Marcar la 2a pista de audio (eng), ponerle idioma a mano y hacerla predeterminada.
                $lvAu.Items[1].Checked  = $true
                $lvAu.Items[1].Selected = $true
                # INTRO confirma lo tecleado: lo normaliza y entera a la lista en el sitio. Se lanza
                # el evento de teclado de verdad (OnKeyDown) para probar el manejador, no el modelo.
                $txL.Text = '  ENG '
                $onKey = $txL.GetType().GetMethod('OnKeyDown', [System.Reflection.BindingFlags]'Instance, NonPublic')
                # El argumento va en un object[] YA TIPADO: metido con @(...) llega envuelto en un
                # PSObject y la reflexion no lo sabe convertir a KeyEventArgs.
                $keyArgs = New-Object object[] 1
                $keyArgs[0] = (New-Object System.Windows.Forms.KeyEventArgs([System.Windows.Forms.Keys]::Enter)).psobject.BaseObject
                [void]$onKey.Invoke($txL, $keyArgs)
                $script:jobLangBox = "$($txL.Text)"
                $script:jobLangRow = "$($lvAu.Items[1].SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'lang')].Text)"
                # 'Detectar sincronia' vuelve a medir las pistas MARCADAS y pisa lo que tuvieran: se le
                # pone a la 2a un retardo de mentira y, como la fixture esta alineada, vuelve a 0.
                $txS = $f.Controls.Find('cvJobAudioSync', $true)[0]
                $txS.Text = '127'
                [void]$onKey.Invoke($txS, $keyArgs)
                $script:jobSyncAntes = "$($lvAu.Items[1].SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'sync')].Text)"
                $f.Controls.Find('cvJobAudioSyncDetect', $true)[0].PerformClick()
                $script:jobSyncDespues = "$($lvAu.Items[1].SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'sync')].Text)"
                # Y la columna 'Empieza (s)': medida en TODAS las pistas, tambien en las no marcadas.
                $ixStart = [int](Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'start')
                $script:jobStarts = (@($lvAu.Items | ForEach-Object { "$($_.SubItems[$ixStart].Text)" }) -join ',')
                $script:jobSyncCaja    = "$($txS.Text)"
                $script:jobSyncMsg     = "$($f.Controls.Find('cvJobMsg', $true)[0].Text)"
                $bDf.PerformClick()
                # Conservar tambien el 3er subtitulo (el ingles), que no entraba solo. Y el mismo
                # Intro en SU barra, que es donde se noto: escribir el idioma y que no se enterara.
                $lvSu.Items[2].Checked  = $true
                $lvSu.Items[2].Selected = $true
                $txS = $f.Controls.Find('cvJobSubLang', $true)[0]
                $txS.Text = 'ENG'
                $keyArgs2 = New-Object object[] 1
                $keyArgs2[0] = (New-Object System.Windows.Forms.KeyEventArgs([System.Windows.Forms.Keys]::Enter)).psobject.BaseObject
                [void]$txS.GetType().GetMethod('OnKeyDown', [System.Reflection.BindingFlags]'Instance, NonPublic').Invoke($txS, $keyArgs2)
                $script:jobSubLangRow = "$($lvSu.Items[2].SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvJobSubColumns) -Key 'lang')].Text)"
                # FASE A6. El escaneo, plegado: una linea con los tres valores, y las cajas ocultas
                # hasta pulsarla.
                $lnk = $f.Controls.Find('cvJobScanFold', $true)[0]
                $boxIni = $f.Controls.Find('cvJobScanStart', $true)[0]
                $script:jobFoldTxt   = "$($lnk.Text)"
                $script:jobFoldAntes = ([bool]$lnk.Visible -and -not [bool]$boxIni.Visible)
                $onLink = $lnk.GetType().GetMethod('OnLinkClicked', [System.Reflection.BindingFlags]'Instance, NonPublic')
                $linkArgs = New-Object object[] 1
                $linkArgs[0] = (New-Object System.Windows.Forms.LinkLabelLinkClickedEventArgs($lnk.Links[0])).psobject.BaseObject
                [void]$onLink.Invoke($lnk, $linkArgs)
                $script:jobFoldDespues = ([bool]$boxIni.Visible -and -not [bool]$lnk.Visible)
                # Listas compactas: el bloque de audio queda al alto de sus pistas (fila fija).
                $script:jobCompact = ("$($lvAu.Parent.Parent.Parent.RowStyles[3].SizeType)" -eq 'Absolute')
                # Editar EN LA CELDA: doble clic en el idioma de la 3a pista, escribir e Intro.
                $ixL = [int](Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'lang')
                $rc  = $lvAu.Items[2].SubItems[$ixL].Bounds
                $chk2Antes = [bool]$lvAu.Items[2].Checked
                $dbl = New-Object object[] 1
                $dbl[0] = (New-Object System.Windows.Forms.MouseEventArgs([System.Windows.Forms.MouseButtons]::Left, 2, ($rc.X + 5), ($rc.Y + 5), 0)).psobject.BaseObject
                [void]$lvAu.GetType().GetMethod('OnMouseDoubleClick', [System.Reflection.BindingFlags]'Instance, NonPublic').Invoke($lvAu, $dbl)
                $ed = @($lvAu.Controls.Find('cvCellEditor', $false))
                $script:jobCellOpen = $ed.Count
                if ($ed.Count -eq 1) {
                    $ed[0].Text = ' ITA '
                    [void]$ed[0].GetType().GetMethod('OnKeyDown', [System.Reflection.BindingFlags]'Instance, NonPublic').Invoke($ed[0], $keyArgs)
                }
                $script:jobCellRow  = "$($lvAu.Items[2].SubItems[$ixL].Text)"
                $script:jobCellBar  = "$($txL.Text)"
                $script:jobCellKeep = ($chk2Antes -eq [bool]$lvAu.Items[2].Checked)
                $bSv.PerformClick()
            } catch {
                $tj.Stop()
                $script:jobErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $tj.Start()
        $savedJob = Show-CvJobWindow -Context $ctxJob -Name 'Serie_2x01' -File $jobFile

        Assert-Eq   'Editor sin excepciones'     '' $script:jobErr
        Assert-True 'Editor: pregunta el perfil de un job nuevo' $script:jobAskedProfile
        Assert-True 'Editor: guardo el job'      $savedJob
        Assert-Eq   'Editor: una fila por pista de audio' 3 $script:jobAudioRows
        Assert-Eq   'Editor: una fila por subtitulo'      4 $script:jobSubRows
        Assert-Eq   'Editor: arranca con la spa marcada'  1 $script:jobChecked
        Assert-True 'Editor: ofrece perfiles'    ($script:jobProfs -ge 2)
        Assert-True 'Editor: se puede reproducir un subtitulo' $script:jobHasSubPlay
        Assert-Eq   'Editor: el escaneo arranca con lo de la configuracion' `
            ('{0}/{1}/{2}' -f [int]$ctxJob.BorderStart, [int]$ctxJob.BorderDur, [int]$ctxJob.BorderSamples) $script:jobScan
        Assert-True 'Editor: el original se puede ver aunque el video se copie' $script:jobOrigOn
        Assert-True 'Editor: sin recorte no hay nada que ver recortado'   (-not $script:jobCropOn)
        Assert-Eq   'Editor: Intro deja el idioma como se guarda'    'eng' $script:jobLangBox
        Assert-Eq   'Editor: y la lista se entera sin salir del campo' 'eng' $script:jobLangRow
        Assert-Eq   'Sincronia: el retardo tecleado llega a la lista' '127' $script:jobSyncAntes
        Assert-True ("Empieza: medida en todas las pistas ({0})" -f $script:jobStarts) (("$($script:jobStarts)" -ne '') -and ("$($script:jobStarts)" -notmatch '\?') -and (@("$($script:jobStarts)".Split(',')).Count -eq 3))
        Assert-Eq   'Sincronia: Detectar lo vuelve a medir (alineada = 0)' (Format-CvNumber 0) $script:jobSyncDespues
        Assert-Eq   'Sincronia: y la caja de la fila tambien'        (Format-CvNumber 0) $script:jobSyncCaja
        Assert-True 'Sincronia: y dice que ninguna lo necesita'      ($script:jobSyncMsg -match 'ninguna necesita')
        Assert-Eq   'Editor: Intro tambien en la barra de subtitulos'  'eng' $script:jobSubLangRow
        Assert-True 'A6: el escaneo sale plegado (linea, sin cajas)'     $script:jobFoldAntes
        Assert-True 'A6: la linea lleva los tres valores'                ($script:jobFoldTxt -match ('{0}\D+{1}\D+{2}\D' -f [int]$ctxJob.BorderStart, [int]$ctxJob.BorderDur, [int]$ctxJob.BorderSamples))
        Assert-True 'A6: al pulsarla salen las cajas'                    $script:jobFoldDespues
        Assert-True 'A6: el audio, al alto de sus pistas'                $script:jobCompact
        Assert-Eq   'A6: doble clic abre el editor de la celda'          1 $script:jobCellOpen
        Assert-Eq   'A6: lo escrito en la celda se normaliza y se queda' 'ita' $script:jobCellRow
        Assert-Eq   'A6: es lo mismo que la barra (su campo, igual)'     'ita' $script:jobCellBar
        Assert-True 'A6: y no marca ni desmarca la pista'                $script:jobCellKeep
    Assert-Eq   'Editor: estan todos los controles del catalogo' '' (@($script:jobFaltan) -join ', ')
        $saved = Read-CvJobDraft -Context $ctxJob -Name 'Serie_2x01'
        Assert-Eq   'Editor: dos pistas de audio' 2 @($saved.Audio).Count
        Assert-Eq   'Editor: la predeterminada primero' 'eng' $saved.Audio[0].Lang
        Assert-True 'Editor: solo una predeterminada' (@($saved.Audio | Where-Object { $_.Default }).Count -eq 1)
        Assert-Eq   'Editor: tres subtitulos'    3 @($saved.Subtitles).Count
        Assert-True 'Editor: el forzado sigue primero' $saved.Subtitles[0].Forced

        # ------------------------------------------------------------------------------------
        # REGRESION: con un perfil AUTO-BORDE, abrir el editor de UNO EN UNO tiene que DETECTAR los
        # bordes solo, igual que la consola. Antes la deteccion solo corria en el recorrido de
        # 'Preparar pendientes' y aqui el recorte se quedaba VACIO sin decir nada.
        Write-Host "`nGuiJob - el perfil AUTO-BORDE detecta al abrir" -ForegroundColor Cyan
        Remove-CvJob -Context $ctxJob -Name 'Serie_2x01'
        $tb = New-Object System.Windows.Forms.Timer
        $tb.Interval = 300
        $script:bordErr   = ''
        $script:bordWaits = 0
        $script:bordProf  = ''
        $script:bordMsg   = ''
        $tb.Add_Tick({
            try {
                $f = @([System.Windows.Forms.Application]::OpenForms)[0]
                if ($null -eq $f) { return }
                # En el dialogo de perfil se elige uno que detecte bordes (lo dice su etiqueta).
                $pl = $f.Controls.Find('cvProfList', $true)
                if ($pl.Count -gt 0) {
                    $ix = -1
                    for ($k = 0; $k -lt $pl[0].Items.Count; $k++) {
                        if ("$($pl[0].Items[$k])" -match 'AUTO-BORDE') { $ix = $k; break }
                    }
                    $script:bordProf = $(if ($ix -ge 0) { "$($pl[0].Items[$ix])" } else { '' })
                    $pl[0].SelectedIndex = [math]::Max(0, $ix)
                    $f.Controls.Find('cvProfOk', $true)[0].PerformClick()
                    return
                }
                $lvChk = $f.Controls.Find('cvJobAudio', $true)[0]
                if ($null -eq $lvChk -or $lvChk.Items.Count -eq 0) {
                    $script:bordWaits++
                    if ($script:bordWaits -gt 150) { $tb.Stop(); $script:bordErr = 'la ventana no llego a cargar'; $f.Close() }
                    return
                }
                $tb.Stop()
                $script:bordMsg = "$($f.Controls.Find('cvJobMsg', $true)[0].Text)"
                $f.Close()
            } catch {
                $tb.Stop()
                $script:bordErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $tb.Start()
        [void](Show-CvJobWindow -Context $ctxJob -Name 'Serie_2x01' -File $jobFile)
        Assert-Eq   'Bordes: sin excepciones'    '' $script:bordErr
        Assert-True 'Bordes: hay perfil AUTO-BORDE en el catalogo' ($script:bordProf -ne '')
        # Lo que se comprueba es que la DETECCION corrio: el mensaje habla de barras/bordes/recorte,
        # en vez del 'listo para guardar' de siempre. Que salga recorte o no depende de la fixture.
        Assert-True 'Bordes: el editor los detecta al abrir' ($script:bordMsg -match 'barras|bordes|[Rr]ecorte')
        Remove-CvJob -Context $ctxJob -Name 'Serie_2x01'

        # ------------------------------------------------------------------------------------
        # AJUSTAR EL PERFIL del job: cambiar UNA cosa (aqui el bitrate de audio) sin tocar el resto.
        # Se abre sin ventana padre para probar el dialogo en aislado.
        Write-Host "`nGuiJob - ajustar el perfil (equivalente al Custom de consola)" -ForegroundColor Cyan
        $profBase = @(Get-CvJobProfileOptions -Context $ctxJob)[1].Prof
        $te = New-Object System.Windows.Forms.Timer
        $te.Interval = 400
        $script:peErr = ''
        $te.Add_Tick({
            try {
                $f = @([System.Windows.Forms.Application]::OpenForms)[0]
                if ($null -eq $f -or $f.Controls.Find('cvPeOk', $true).Count -eq 0) { return }
                $te.Stop()
                $f.Controls.Find('cvPeAudioBitrate', $true)[0].Text = '320k'
                $f.Controls.Find('cvPeOk', $true)[0].PerformClick()
            } catch {
                $te.Stop(); $script:peErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $te.Start()
        $profTuned = Show-CvProfileEditorWindow -Context $ctxJob -Prof $profBase
        $te.Stop()
        Assert-Eq   'Ajustar perfil: sin excepciones' '' $script:peErr
        Assert-True 'Ajustar perfil: devuelve un perfil' ($null -ne $profTuned)
        Assert-Eq   'Ajustar perfil: cambia el bitrate' '320k' "$($profTuned.AudioBitrate)"
        # Y NO cambia nada mas: encoder, control de tasa, bordes y escalado siguen igual. Ojo, esto
        # cubre el fallo de que un valor que no esta en el catalogo (encoder 'auto') se perdiera.
        Assert-Eq   'Ajustar perfil: mismo encoder'  "$($profBase.VideoEncoder)" "$($profTuned.VideoEncoder)"
        Assert-Eq   'Ajustar perfil: mismo Qmin'     "$($profBase.Qmin)"         "$($profTuned.Qmin)"
        Assert-Eq   'Ajustar perfil: mismo Qmax'     "$($profBase.Qmax)"         "$($profTuned.Qmax)"
        Assert-Eq   'Ajustar perfil: mismos bordes'  "$($profBase.DetectBorder)" "$($profTuned.DetectBorder)"
        Assert-Eq   'Ajustar perfil: mismo escalado' "$($profBase.ChangeSize)"   "$($profTuned.ChangeSize)"
        Assert-Eq   'Ajustar perfil: mismo maxWidth' "$($profBase.MaxWidth)"     "$($profTuned.MaxWidth)"
        # Cancelar no devuelve nada (no se cambia el perfil por abrir el dialogo).
        $te2 = New-Object System.Windows.Forms.Timer
        $te2.Interval = 400
        $te2.Add_Tick({
            $f = @([System.Windows.Forms.Application]::OpenForms)[0]
            if ($null -eq $f -or $f.Controls.Find('cvPeCancel', $true).Count -eq 0) { return }
            $te2.Stop()
            $f.Controls.Find('cvPeCancel', $true)[0].PerformClick()
        })
        $te2.Start()
        Assert-True 'Ajustar perfil: cancelar no devuelve nada' ($null -eq (Show-CvProfileEditorWindow -Context $ctxJob -Prof $profBase))
        $te2.Stop()

        # ------------------------------------------------------------------------------------
        # GUARDAR el perfil ajustado como PERFIL PROPIO (config.json -> 'profiles'): con -CfgPath el
        # editor ensena el nombre y el boton de guardar, y lo guardado sale ya en el menu de perfiles.
        Write-Host "`nGuiProfileEditorWindow - guardar un perfil propio desde la ventana" -ForegroundColor Cyan
        $tg = New-Object System.Windows.Forms.Timer
        $tg.Interval = 400
        $script:pgErr  = ''
        $script:pgName = 0
        $script:pgSave = 0
        $tg.Add_Tick({
            try {
                $f = @([System.Windows.Forms.Application]::OpenForms)[0]
                if ($null -eq $f -or $f.Controls.Find('cvPeSave', $true).Count -eq 0) { return }
                $tg.Stop()
                $script:pgName = @($f.Controls.Find('cvPeName', $true)).Count
                $script:pgSave = @($f.Controls.Find('cvPeSave', $true)).Count
                $f.Controls.Find('cvPeAudioBitrate', $true)[0].Text = '256k'
                $f.Controls.Find('cvPeName', $true)[0].Text = 'Serie de prueba'
                $f.Controls.Find('cvPeSave', $true)[0].PerformClick()
            } catch {
                $tg.Stop(); $script:pgErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $tg.Start()
        $profSaved = Show-CvProfileEditorWindow -Context $ctxJob -Prof $profBase -CfgPath $tmpCfg
        $tg.Stop()
        Assert-Eq   'Guardar perfil: sin excepciones'    '' $script:pgErr
        Assert-Eq   'Guardar perfil: hay caja de nombre'  1 $script:pgName
        Assert-Eq   'Guardar perfil: hay boton de guardar' 1 $script:pgSave
        Assert-True 'Guardar perfil: devuelve el perfil' ($null -ne $profSaved)
        $guardados = @(Get-CvConfigProfiles -Path $tmpCfg)
        Assert-Eq   'Guardar perfil: queda en el config'  1 $guardados.Count
        Assert-Eq   'Guardar perfil: con su nombre'       'Serie de prueba' (Get-CvProfileLabel $guardados[0])
        Assert-Eq   'Guardar perfil: con lo ajustado'     '256k' "$((ConvertTo-CvProfile $guardados[0]).AudioBitrate)"
        # Y a partir de ahi es UNO MAS del menu de perfiles (con su nombre, marcado como [config]).
        $optsCfg = @(Get-CvJobProfileOptions -Context $ctxJob -Profiles $guardados)
        $mio = @($optsCfg | Where-Object { $_.Label -eq 'Serie de prueba' })
        Assert-Eq   'Guardar perfil: sale en el menu'     1 $mio.Count
        Assert-Eq   'Guardar perfil: es de config.json'   'config.json' "$($mio[0].Group)"
        # Sin nombre no se guarda (y el aviso es modal, asi que aqui NO se pulsa guardar en vacio:
        # eso lo cubre Test-CvProfileName en los tests unitarios).

        # El dialogo de perfil ensena los propios y ofrece crear/borrar.
        $td = New-Object System.Windows.Forms.Timer
        $td.Interval = 400
        $script:pdErr   = ''
        $script:pdItems = ''
        $script:pdNew   = 0
        $script:pdDel   = 0
        $td.Add_Tick({
            try {
                $f = @([System.Windows.Forms.Application]::OpenForms)[0]
                if ($null -eq $f -or $f.Controls.Find('cvProfList', $true).Count -eq 0) { return }
                $td.Stop()
                $lp = $f.Controls.Find('cvProfList', $true)[0]
                $script:pdItems = (@($lp.Items) -join '|')
                $script:pdNew   = @($f.Controls.Find('cvProfNew', $true)).Count
                $script:pdDel   = @($f.Controls.Find('cvProfDel', $true)).Count
                # Marcar el perfil propio y aceptar: tiene que devolver ESE perfil.
                for ($k = 0; $k -lt $lp.Items.Count; $k++) {
                    if ("$($lp.Items[$k])" -match 'AC3|256K') { $lp.SelectedIndex = $k }
                }
                $f.Controls.Find('cvProfOk', $true)[0].PerformClick()
            } catch {
                $td.Stop(); $script:pdErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $td.Start()
        $profPick = Show-CvJobProfileDialog -Context $ctxJob
        $td.Stop()
        Assert-Eq   'Dialogo perfil: sin excepciones'  '' $script:pdErr
        Assert-True 'Dialogo perfil: ensena los propios' ($script:pdItems -match '\[config\]')
        Assert-Eq   'Dialogo perfil: ofrece crear'     1 $script:pdNew
        Assert-Eq   'Dialogo perfil: ofrece borrar'    1 $script:pdDel
        Assert-True 'Dialogo perfil: devuelve el elegido' ($null -ne $profPick)
        # Se limpia para no ensuciar el resto de la bateria (el config temporal es compartido).
        [void](Remove-CvConfigProfile -Path $tmpCfg -Label 'Serie de prueba')
        Assert-Eq   'Guardar perfil: se puede borrar'  0 (@(Get-CvConfigProfiles -Path $tmpCfg)).Count

        # ------------------------------------------------------------------------------------
        # REGRESION: el desplegable tiene que ensenar el perfil QUE TIENE EL JOB, aunque no sea
        # ninguno del catalogo. Pasa siempre con 'Auto', que se guarda YA RESUELTO al encoder de este
        # equipo: al no casar, el combo caia en la primera entrada (COPY) y guardar convertia el job
        # a copy sin querer.
        $profRaro = New-CvProfile -VideoEncoder 'libx265' -Crf 30 -AudioEncoder 'aac_coder' -AudioBitrate '128k'
        $lblRaro  = Format-CvProfileLabel -Prof $profRaro
        Assert-True 'Perfil del job: no esta en el catalogo' (@(Get-CvJobProfileOptions -Context $ctxJob | Where-Object { (Format-CvProfileLabel -Prof $_.Prof) -eq $lblRaro }).Count -eq 0)
        $dRaro = New-CvJobDraft -Context $ctxJob -Prof $profRaro -Info $jobInfo -File $jobFile
        [void](Save-CvJobDraft -Context $ctxJob -Draft $dRaro -Info $jobInfo)

        $tp = New-Object System.Windows.Forms.Timer
        $tp.Interval = 300
        $script:profErr = ''
        $script:profSel = ''
        $script:profWaits = 0
        $tp.Add_Tick({
            try {
                $f = @([System.Windows.Forms.Application]::OpenForms)[0]
                if ($null -eq $f) { return }
                # Con el job YA creado no debe preguntar el perfil: si sale el dialogo, es un fallo.
                if ($f.Controls.Find('cvProfList', $true).Count -gt 0) {
                    $tp.Stop(); $script:profErr = 'pregunto el perfil de un job que ya existe'; $f.Close(); return
                }
                $cb = $f.Controls.Find('cvJobProfile', $true)[0]
                if ($null -eq $cb -or -not $cb.Enabled) {
                    $script:profWaits++
                    if ($script:profWaits -gt 100) { $tp.Stop(); $script:profErr = 'la ventana no llego a cargar'; $f.Close() }
                    return
                }
                $tp.Stop()
                $script:profSel = "$($cb.SelectedItem)"
                $f.Controls.Find('cvJobSave', $true)[0].PerformClick()
            } catch {
                $tp.Stop()
                $script:profErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $tp.Start()
        [void](Show-CvJobWindow -Context $ctxJob -Name 'Serie_2x01' -File $jobFile)
        $tp.Stop()
        Assert-Eq   'Perfil del job: sin excepciones'  '' $script:profErr
        Assert-True 'Perfil del job: se ensena el suyo' ($script:profSel -match [regex]::Escape($lblRaro))
        Assert-True 'Perfil del job: no cae en COPY'    ($script:profSel -notmatch 'V: COPY')
        Assert-Eq   'Perfil del job: se guarda igual'   'libx265' "$((Read-CvJobDraft -Context $ctxJob -Name 'Serie_2x01').Prof.VideoEncoder)"

        # ------------------------------------------------------------------------------------
        # 'Guardar y siguiente' (abierto desde la cola, -ShowNext): el boton guarda igual que 'Guardar
        # job' y avisa (Result.Next) de que hay que abrir el siguiente. En el ultimo sale apagado, y
        # sin -ShowNext (Preparar pendientes) no esta.
        Write-Host "`nGuiJob - guardar y siguiente" -ForegroundColor Cyan
        $script:nxCasos = @()
        foreach ($caso in @(
            @{ N = 'con siguiente'; Show = $true;  Next = 'Serie_2x02'; Click = $true }
            @{ N = 'el ultimo';     Show = $true;  Next = '';           Click = $false }
            @{ N = 'sin el boton';  Show = $false; Next = '';           Click = $false }
        )) {
            $script:nxErr = ''
            $script:nxHay = $false
            $script:nxOn  = $false
            $script:nxWaits = 0
            $script:nxCaso = $caso
            $tn = New-Object System.Windows.Forms.Timer
            $tn.Interval = 300
            $tn.Add_Tick({
                try {
                    $f = @([System.Windows.Forms.Application]::OpenForms)[0]
                    if ($null -eq $f) { return }
                    $sv = $f.Controls.Find('cvJobSave', $true)[0]
                    if ($null -eq $sv -or -not $sv.Enabled) {
                        $script:nxWaits++
                        if ($script:nxWaits -gt 100) { $tn.Stop(); $script:nxErr = 'la ventana no llego a cargar'; $f.Close() }
                        return
                    }
                    $tn.Stop()
                    $bn = @($f.Controls.Find('cvJobSaveNext', $true))
                    $script:nxHay = ($bn.Count -gt 0)
                    if ($script:nxHay) { $script:nxOn = [bool]$bn[0].Enabled }
                    if ([bool]$script:nxCaso.Click -and $script:nxHay) { $bn[0].PerformClick() } else { $f.Close() }
                } catch {
                    $tn.Stop()
                    $script:nxErr = "$_"
                    foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
                }
            })
            $nxRes = @{ Next = $false }
            $tn.Start()
            if ([bool]$caso.Show) {
                $nxSaved = Show-CvJobWindow -Context $ctxJob -Name 'Serie_2x01' -File $jobFile -ShowNext -NextName "$($caso.Next)" -Result $nxRes
            } else {
                $nxSaved = Show-CvJobWindow -Context $ctxJob -Name 'Serie_2x01' -File $jobFile -Result $nxRes
            }
            $tn.Stop()
            Assert-Eq ("Guardar y siguiente ({0}): sin excepciones" -f $caso.N) '' $script:nxErr
            if ($caso.N -eq 'con siguiente') {
                Assert-True 'Guardar y siguiente: el boton esta'          $script:nxHay
                Assert-True 'Guardar y siguiente: encendido'              $script:nxOn
                Assert-True 'Guardar y siguiente: guarda'                 ([bool]$nxSaved)
                Assert-True 'Guardar y siguiente: pide abrir el siguiente' ([bool]$nxRes.Next)
            } elseif ($caso.N -eq 'el ultimo') {
                Assert-True 'Guardar y siguiente: en el ultimo, esta'      $script:nxHay
                Assert-Eq   'Guardar y siguiente: en el ultimo, apagado'   $false $script:nxOn
                Assert-Eq   'Guardar y siguiente: cerrar no pide seguir'   $false ([bool]$nxRes.Next)
            } else {
                Assert-Eq   'Guardar y siguiente: sin -ShowNext no esta'   $false $script:nxHay
            }
        }

        # ATAJOS del editor: Ctrl+S guarda, Esc cancela... salvo que el Esc sea de OTRO: editando una
        # celda deshace esa celda, y con un desplegable abierto lo cierra; en esos casos el editor SIGUE
        # abierto (con la CancelButton de WinForms se cerraba y se perdia lo hecho). La tecla se le da a
        # la VENTANA por su OnKeyDown (KeyPreview: la ve antes que el control), como al pulsarla.
        Write-Host "`nGuiJob - atajos de teclado" -ForegroundColor Cyan
        $kyKey = {
            param($Form, [System.Windows.Forms.Keys]$Keys)
            $a = New-Object object[] 1
            $a[0] = (New-Object System.Windows.Forms.KeyEventArgs($Keys)).psobject.BaseObject
            [void]$Form.GetType().GetMethod('OnKeyDown', [System.Reflection.BindingFlags]'Instance, NonPublic').Invoke($Form, $a)
        }
        foreach ($caso in @('ctrl+s', 'esc', 'esc en celda')) {
            $script:kyErr = ''
            $script:kyPaso = 0
            $script:kyPasoVisto = 0
            $script:kyWaits = 0
            $script:kyCaso = $caso
            $script:kyAbiertoCelda = $null
            $script:kyCeldaFuera   = $false
            $script:kyAbiertoCombo = $null
            $script:kyComboProbado = $false
            $tk = New-Object System.Windows.Forms.Timer
            $tk.Interval = 300
            # El temporizador NO se para hasta que la ventana se cierra: es tambien el limite de cada
            # paso (si una tecla no hace lo que debe, se cierra la ventana a la fuerza y se dice donde).
            $tk.Add_Tick({
                try {
                    $f = @([System.Windows.Forms.Application]::OpenForms | Where-Object { @($_.Controls.Find('cvJobSave', $true)).Count -gt 0 })
                    if ($script:kyPaso -ne $script:kyPasoVisto) { $script:kyPasoVisto = $script:kyPaso; $script:kyWaits = 0 }
                    $script:kyWaits++
                    if ($script:kyWaits -gt 100) {
                        $tk.Stop()
                        $script:kyErr = ("se quedo en el paso {0}" -f $script:kyPaso)
                        foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
                        return
                    }
                    if ($f.Count -eq 0) { return }
                    $f = $f[0]
                    if ($script:kyPaso -eq 0) {
                        $sv = $f.Controls.Find('cvJobSave', $true)[0]
                        if (-not $sv.Enabled) { return }
                        if ($script:kyCaso -eq 'ctrl+s') {
                            $script:kyPaso = 9
                            & $kyKey $f ([System.Windows.Forms.Keys]::Control -bor [System.Windows.Forms.Keys]::S)
                            return
                        }
                        if ($script:kyCaso -eq 'esc') {
                            $script:kyPaso = 9
                            & $kyKey $f ([System.Windows.Forms.Keys]::Escape)
                            return
                        }
                        # Una celda en edicion (doble clic en el idioma de la 1a pista) y Esc a la VENTANA:
                        # tiene que cederlo (el editor sigue abierto).
                        $script:kyPaso = 1
                        $lvA = $f.Controls.Find('cvJobAudio', $true)[0]
                        $ixL = [int](Get-CvGuiCatalogIndex -Items (Get-CvJobAudioColumns) -Key 'lang')
                        $rc  = $lvA.Items[0].SubItems[$ixL].Bounds
                        $dbl = New-Object object[] 1
                        $dbl[0] = (New-Object System.Windows.Forms.MouseEventArgs([System.Windows.Forms.MouseButtons]::Left, 2, ($rc.X + 5), ($rc.Y + 5), 0)).psobject.BaseObject
                        [void]$lvA.GetType().GetMethod('OnMouseDoubleClick', [System.Reflection.BindingFlags]'Instance, NonPublic').Invoke($lvA, $dbl)
                        & $kyKey $f ([System.Windows.Forms.Keys]::Escape)
                        $script:kyAbiertoCelda = (-not $f.IsDisposed -and $f.Visible)
                        return
                    }
                    $lvA = $f.Controls.Find('cvJobAudio', $true)[0]
                    $celdas = @($lvA.Controls.Find('cvCellEditor', $false) | Where-Object { -not $_.IsDisposed })
                    if ($script:kyPaso -eq 1) {
                        # El Esc de la PROPIA celda: la deshace (se retira en diferido, ver paso 2).
                        $script:kyPaso = 2
                        if ($celdas.Count -gt 0) {
                            $ea = New-Object object[] 1
                            $ea[0] = (New-Object System.Windows.Forms.KeyEventArgs([System.Windows.Forms.Keys]::Escape)).psobject.BaseObject
                            [void]$celdas[0].GetType().GetMethod('OnKeyDown', [System.Reflection.BindingFlags]'Instance, NonPublic').Invoke($celdas[0], $ea)
                        }
                        return
                    }
                    if ($script:kyPaso -eq 2) {
                        # Esperar a que la celda se haya ido de verdad (la quita un BeginInvoke).
                        if ($celdas.Count -gt 0) { return }
                        $script:kyCeldaFuera = $true
                        $script:kyPaso = 3
                        # Un desplegable ABIERTO: su Esc tampoco cierra el editor.
                        $cb = $f.Controls.Find('cvJobProfile', $true)[0]
                        try { $cb.DroppedDown = $true } catch { }
                        if ($cb.DroppedDown) {
                            $script:kyComboProbado = $true
                            & $kyKey $f ([System.Windows.Forms.Keys]::Escape)
                            $script:kyAbiertoCombo = (-not $f.IsDisposed -and $f.Visible)
                            $cb.DroppedDown = $false
                        }
                        return
                    }
                    if ($script:kyPaso -eq 3) {
                        # Ya sin nada abierto, Esc cancela.
                        $script:kyPaso = 9
                        & $kyKey $f ([System.Windows.Forms.Keys]::Escape)
                    }
                } catch {
                    $tk.Stop()
                    $script:kyErr = "$_"
                    foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
                }
            })
            $tk.Start()
            $kySaved = Show-CvJobWindow -Context $ctxJob -Name 'Serie_2x01' -File $jobFile
            $tk.Stop()
            Assert-Eq ("Atajos ({0}): sin excepciones" -f $caso) '' $script:kyErr
            if ($caso -eq 'ctrl+s') {
                Assert-True 'Atajos: Ctrl+S guarda (y cierra)'      ([bool]$kySaved)
            } elseif ($caso -eq 'esc') {
                Assert-Eq   'Atajos: Esc cierra sin guardar'        $false ([bool]$kySaved)
            } else {
                Assert-True 'Atajos: Esc editando una celda NO cierra el editor' ([bool]$script:kyAbiertoCelda)
                Assert-True 'Atajos: el Esc de la celda la deshace'              ([bool]$script:kyCeldaFuera)
                if ($script:kyComboProbado) {
                    Assert-True 'Atajos: Esc con un desplegable abierto NO lo cierra' ([bool]$script:kyAbiertoCombo)
                } else {
                    Write-Skip 'Atajos: Esc con un desplegable abierto' 'el desplegable no se pudo abrir sin foco'
                }
                Assert-Eq   'Atajos: y despues, Esc cancela'        $false ([bool]$kySaved)
            }
        }
        # El catalogo (Get-CvJobShortcuts) y su resolucion (Find-CvQueueShortcut -Items, la de la cola).
        $kyCat = Get-CvJobShortcuts
        Assert-Eq   'Atajos: Ctrl+S es Guardar'             'cvJobSave'     "$((Find-CvQueueShortcut -Key 'S' -Ctrl $true -Items $kyCat).Button)"
        Assert-True 'Atajos: la S sola no guarda'           ($null -eq (Find-CvQueueShortcut -Key 'S' -Ctrl $false -Items $kyCat))
        Assert-Eq   'Atajos: Ctrl+Intro es Guardar y siguiente' 'cvJobSaveNext' "$((Find-CvQueueShortcut -Key 'Return' -Ctrl $true -Items $kyCat).Button)"
        Assert-True 'Atajos: Intro solo no hace nada'       ($null -eq (Find-CvQueueShortcut -Key 'Return' -Ctrl $false -Items $kyCat))
        $kyEsc = Find-CvQueueShortcut -Key 'Escape' -Ctrl $false -Items $kyCat
        Assert-Eq   'Atajos: Esc es Cancelar'               'cvJobCancel'   "$($kyEsc.Button)"
        Assert-True 'Atajos: y Esc se cede si es de otro'   ([bool]$kyEsc.Yield)
        $kyBotones = @('cvJobSave', 'cvJobSaveNext', 'cvJobCancel')
        Assert-True 'Atajos: todos apuntan a un boton del editor' (@($kyCat | Where-Object { $kyBotones -notcontains "$($_.Button)" }).Count -eq 0)

        # La CADENA desde la cola: Editar el primero, 'Guardar y siguiente' y tiene que abrirse el
        # editor del SIGUIENTE editable de la lista (Get-CvQueueNextEditable), con su fila marcada en
        # la cola. Un video de verdad sin preparar justo detras, para que el siguiente se pueda abrir.
        Write-Host "`nGuiConvert - guardar y siguiente desde la cola" -ForegroundColor Cyan
        Copy-Item -LiteralPath $fixture -Destination (Join-Path $ctxJob.Original 'Serie_2x01b.mkv') -Force
        $chEsperado = Get-CvQueueNextEditable -Rows @(Get-CvQueueStatus -Context $ctxJob) -After 'Serie_2x01'
        if ($null -eq $chEsperado) {
            Write-Skip 'Guardar y siguiente desde la cola' 'no hay ninguna fila editable detras de Serie_2x01'
        } else {
            $script:chErr   = ''
            $script:chPaso  = 0
            $script:chPasoVisto = 0
            $script:chWaits = 0
            $script:chTitulo2 = ''
            $script:chMarcada = ''
            $tc = New-Object System.Windows.Forms.Timer
            $tc.Interval = 300
            $tc.Add_Tick({
                try {
                    $fs  = @([System.Windows.Forms.Application]::OpenForms)
                    $col = @($fs | Where-Object { @($_.Controls.Find('cvQueue', $true)).Count -gt 0 })
                    $ed  = @($fs | Where-Object { @($_.Controls.Find('cvJobSave', $true)).Count -gt 0 })
                    # El limite cuenta POR PASO: asi, si algo se queda esperando, dice en cual.
                    if ($script:chPaso -ne $script:chPasoVisto) { $script:chPasoVisto = $script:chPaso; $script:chWaits = 0 }
                    $script:chWaits++
                    if ($script:chWaits -gt 100) { $tc.Stop(); $script:chErr = ("se quedo en el paso {0}" -f $script:chPaso); $fs | ForEach-Object { $_.Close() }; return }
                    if ($script:chPaso -eq 0) {
                        # La cola montada: marcar Serie_2x01 y pulsar Editar (abre el editor, MODAL: este
                        # temporizador sigue sonando dentro y atiende los pasos siguientes).
                        if ($col.Count -eq 0) { return }
                        $lvq = $col[0].Controls.Find('cvQueue', $true)[0]
                        $ix = -1
                        for ($k = 0; $k -lt $lvq.Items.Count; $k++) { if ($lvq.Items[$k].Text -eq 'Serie_2x01') { $ix = $k } }
                        if ($ix -lt 0) { return }
                        # El paso avanza ANTES de tocar la lista: marcar la fila dispara el manejador de
                        # la cola, que deja pasar mensajes, y entre ellos entra OTRO tick; si aun viera el
                        # paso 0 haria la cadena entera dentro de este, cerraria la cola y al volver aqui
                        # se marcaba una fila de una lista ya destruida (NullReferenceException).
                        $script:chPaso = 1
                        $lvq.SelectedItems.Clear()
                        $lvq.Items[$ix].Selected = $true
                        $col[0].Controls.Find('cvPrepareGui', $true)[0].PerformClick()
                        # Aqui se vuelve cuando se cierra la cadena entera: se cierra la cola.
                        $script:chPaso = 9
                        $col[0].Close()
                        return
                    }
                    if ($script:chPaso -eq 1) {
                        # El primer editor, cargado: 'Guardar y siguiente'.
                        if ($ed.Count -eq 0) { return }
                        $bn = @($ed[0].Controls.Find('cvJobSaveNext', $true))
                        if ($bn.Count -eq 0 -or -not $bn[0].Enabled) { return }
                        $script:chPaso = 2
                        $bn[0].PerformClick()
                        return
                    }
                    if ($script:chPaso -eq 2) {
                        # El SIGUIENTE se abre como se abre siempre: si ya tiene job, su editor; si esta
                        # SIN PREPARAR, primero el dialogo del perfil (como al editarlo a mano). Las dos
                        # cosas cuentan: se mira de que archivo es y que fila tiene marcada la cola, y se
                        # cancela (eso corta la cadena).
                        $dlg = @($fs | Where-Object { @($_.Controls.Find('cvProfList', $true)).Count -gt 0 })
                        if ($dlg.Count -gt 0) {
                            $script:chTitulo2 = ("{0} {1}" -f $dlg[0].Text, ((@($dlg[0].Controls) | ForEach-Object { "$($_.Text)" }) -join ' '))
                            $lvq = $col[0].Controls.Find('cvQueue', $true)[0]
                            $script:chMarcada = $(if ($lvq.SelectedItems.Count -gt 0) { "$($lvq.SelectedItems[0].Text)" } else { '' })
                            $script:chPaso = 3
                            $dlg[0].Controls.Find('cvProfCancel', $true)[0].PerformClick()
                            return
                        }
                        if ($ed.Count -eq 0) { return }
                        $script:chTitulo2 = "$($ed[0].Text)"
                        $lvq = $col[0].Controls.Find('cvQueue', $true)[0]
                        $script:chMarcada = $(if ($lvq.SelectedItems.Count -gt 0) { "$($lvq.SelectedItems[0].Text)" } else { '' })
                        $script:chPaso = 3
                        $ed[0].Controls.Find('cvJobCancel', $true)[0].PerformClick()
                    }
                } catch {
                    $tc.Stop()
                    $script:chErr = "$_"
                    foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
                }
            })
            $tc.Start()
            [void](Show-CvConvertWindow -Context $ctxJob -Root $tmpRoot -CfgPath $tmpCfg -CfgName 'config.json')
            $tc.Stop()
            Assert-Eq   'Cadena: sin excepciones'                     '' $script:chErr
            Assert-True ("Cadena: se abre el siguiente ({0})" -f $chEsperado.Name) ($script:chTitulo2 -match [regex]::Escape("$($chEsperado.Name)"))
            Assert-Eq   'Cadena: y la cola lo marca'                  "$($chEsperado.Name)" $script:chMarcada
        }
        Remove-Item -LiteralPath (Join-Path $ctxJob.Original 'Serie_2x01b.mkv') -Force -ErrorAction SilentlyContinue
        Remove-CvJob -Context $ctxJob -Name 'Serie_2x01b'

        # ------------------------------------------------------------------------------------
        # PREPARAR PENDIENTES de punta a punta: elegir perfil UNA vez y recorrer los archivos.
        # Un solo temporizador va atendiendo las ventanas segun aparecen (primero el dialogo del
        # perfil, luego la del recorrido), que es como se encadenan en la vida real.
        Write-Host "`nGuiJob - preparar pendientes (recorrido completo)" -ForegroundColor Cyan
        Remove-CvJob -Context $ctxJob -Name 'Serie_2x01'
        Copy-Item -LiteralPath $fixture -Destination (Join-Path $ctxJob.Original 'Serie_3x01.mkv') -Force
        $pendientes = @(
            [pscustomobject]@{
                Name = 'Serie_3x01'
                Path = (Join-Path $ctxJob.Original 'Serie_3x01.mkv')
            }
        )
        $tw = New-Object System.Windows.Forms.Timer
        $tw.Interval = 300
        $script:wizErr   = ''
        $script:wizProfs = 0
        $script:wizRows  = ''
        $script:wizWaits = 0
        $tw.Add_Tick({
            try {
                $f = @([System.Windows.Forms.Application]::OpenForms)[0]
                if ($null -eq $f) { return }
                $pl = $f.Controls.Find('cvProfList', $true)
                if ($pl.Count -gt 0) {
                    # Dialogo del perfil: el primero del catalogo (copy) para que el recorrido sea
                    # rapido y deterministico (sin recodificar no hay escaneo de bordes).
                    $script:wizProfs = $pl[0].Items.Count
                    $pl[0].SelectedIndex = 0
                    $f.Controls.Find('cvProfOk', $true)[0].PerformClick()
                    return
                }
                $cl = $f.Controls.Find('cvPrepClose', $true)
                if ($cl.Count -gt 0) {
                    # Ventana del recorrido: esperar a que termine (el boton pasa a 'Cerrar').
                    if ("$($cl[0].Text)" -ne 'Cerrar') {
                        $script:wizWaits++
                        if ($script:wizWaits -gt 200) { $tw.Stop(); $script:wizErr = 'el recorrido no termino'; $f.Close() }
                        return
                    }
                    # El pie, MEDIDO: el boton salia con 116 px de alto dentro de un pie de 38
                    # (la fila del TableLayoutPanel no tenia estilo y se daba por AutoSize), asi que
                    # su rotulo -centrado en esa altura- caia FUERA de lo que se ve: la ventana
                    # parecia no tener boton. Se comprueba que cabe, no que exista.
                    $script:wizBtnText = "$($cl[0].Text)"
                    $script:wizBtnFits = ([int]$cl[0].Height -le [int]$cl[0].Parent.Height)
                    $script:wizAuto    = ($f.Controls.Find('cvPrepAutoClose', $true).Count -eq 1)
                    $lst = $f.Controls.Find('cvPrepList', $true)[0]
                    $script:wizRows = (@($lst.Items | ForEach-Object { "{0}={1}" -f $_.Text, $_.SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvPrepareColumns) -Key 'state')].Text }) -join ',')
                    $script:wizCols = (@($lst.Columns | ForEach-Object { "$($_.Text)" }) -join '|')
                # Sin barra horizontal de entrada: las columnas caben en lo que mide la lista.
                $script:wizColsW = 0; foreach ($cc in $lst.Columns) { $script:wizColsW += [int]$cc.Width }
                $script:wizListW = [int]$lst.ClientSize.Width
                    $script:wizBord = (@($lst.Items | ForEach-Object { "$($_.SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvPrepareColumns) -Key 'borders')].Text)" }) -join ',')
                    $tw.Stop()
                    $cl[0].PerformClick()
                }
            } catch {
                $tw.Stop()
                $script:wizErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $tw.Start()
        $nPrep = Show-CvPrepareWindow -Context $ctxJob -Files $pendientes
        $tw.Stop()

        Assert-Eq   'Recorrido sin excepciones'  '' $script:wizErr
        Assert-True 'Recorrido: el dialogo lista perfiles' ($script:wizProfs -ge 2)
        Assert-Eq   'Recorrido: un job preparado' 1 $nPrep
        Assert-Eq   'Recorrido: el boton del pie dice Cerrar al terminar' (Get-CvText -Key 'comun.cerrar') $script:wizBtnText
        Assert-True 'Recorrido: y CABE en el pie (si no, su rotulo no se ve)' $script:wizBtnFits
        Assert-True 'Recorrido: esta la casilla de cerrar al terminar'       $script:wizAuto
        Assert-Eq   'Recorrido: estado de la fila' 'Serie_3x01=preparado' $script:wizRows
        # Columna de bordes: se ve de un vistazo si ha entrado el recorte. El perfil del recorrido es
        # 'copy' (no se toca la imagen), asi que la celda queda vacia; el texto lo fija su test unitario.
        Assert-True 'Recorrido: las columnas caben (sin barra horizontal)' ($script:wizColsW -le $script:wizListW)
Assert-Eq   'Recorrido: columna de bordes' (@('prep.col.archivo', 'prep.col.estado', 'prep.col.bordes', 'prep.col.detalle' | ForEach-Object { Get-CvText -Key $_ }) -join '|') $script:wizCols
        Assert-Eq   'Recorrido: en copy no dice nada' '' $script:wizBord
        Assert-True 'Recorrido: existe el job'    (Test-CvJob -Context $ctxJob -Name 'Serie_3x01')
        $jw = Read-CvJobDraft -Context $ctxJob -Name 'Serie_3x01'
        Assert-Eq   'Recorrido: perfil aplicado'  'copy' "$($jw.Prof.VideoEncoder)"
        # Y la cola ya lo ve preparado, que es el efecto que se busca.
        Assert-Eq   'Recorrido: la cola lo ve en cola' 'queued' (@(Get-CvQueueStatus -Context $ctxJob) | Where-Object { $_.Name -eq 'Serie_3x01' }).State

        # ------------------------------------------------------------------------------------
        # NO SE PARA mientras respondes: el analisis va en segundo plano. El PRIMER archivo pide
        # revision (dos pistas de video: ni con 'copy' se elige sola) y el SEGUNDO no; mientras el
        # editor del primero esta abierto, el segundo tiene que quedar PREPARADO -antes se quedaba
        # esperando a que le dieras a guardar-. Solo entonces se guarda el primero.
        Write-Host "`nGuiJob - preparar pendientes: sigue con el resto mientras revisas uno" -ForegroundColor Cyan
        Copy-Item -LiteralPath (Join-Path $Root 'test\pistas-video-multiple.mkv') -Destination (Join-Path $ctxJob.Original 'Serie_4x01.mkv') -Force
        Copy-Item -LiteralPath $fixture -Destination (Join-Path $ctxJob.Original 'Serie_4x02.mkv') -Force
        $pend2 = @(
            [pscustomobject]@{
                Name = 'Serie_4x01'
                Path = (Join-Path $ctxJob.Original 'Serie_4x01.mkv')
            }
            [pscustomobject]@{
                Name = 'Serie_4x02'
                Path = (Join-Path $ctxJob.Original 'Serie_4x02.mkv')
            }
        )
        $t2 = New-Object System.Windows.Forms.Timer
        $t2.Interval = 300
        $script:bgErr     = ''
        $script:bgEditors = 0
        $script:bgWhile   = ''
        $script:bgWaits   = 0
        $script:bgRows    = ''
        $script:bgEdOpen  = $false
        $t2.Add_Tick({
            try {
                $forms = @([System.Windows.Forms.Application]::OpenForms)
                $pl = @($forms | ForEach-Object { $_.Controls.Find('cvProfList', $true) } | Where-Object { $_ })
                if ($pl.Count -gt 0) {
                    $pl[0].SelectedIndex = 0
                    @($forms | ForEach-Object { $_.Controls.Find('cvProfOk', $true) } | Where-Object { $_ })[0].PerformClick()
                    return
                }
                $sv = @($forms | ForEach-Object { $_.Controls.Find('cvJobSave', $true) } | Where-Object { $_ })
                $lst = @($forms | ForEach-Object { $_.Controls.Find('cvPrepList', $true) } | Where-Object { $_ })
                if ($sv.Count -gt 0) {
                    # El editor del PRIMERO esta abierto: esperar a que el segundo quede preparado.
                    if (-not $script:bgEdOpen) { $script:bgEdOpen = $true; $script:bgEditors++ }
                    $row2 = "$($lst[0].Items[1].SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvPrepareColumns) -Key 'state')].Text)"
                    if ($row2 -ne (Get-CvText -Key 'prep.est.preparado')) {
                        $script:bgWaits++
                        if ($script:bgWaits -gt 200) { $t2.Stop(); $script:bgErr = "el segundo no se preparo con el editor abierto (estado: $row2)"; foreach ($fm in $forms) { $fm.Close() } }
                        return
                    }
                    $script:bgWhile = $row2
                    # El editor puede estar TODAVIA analizando (el segundo se prepara en segundo plano y
                    # puede acabar antes): se le espera. Solo es un fallo si no se puede guardar ya
                    # terminado, o si no termina nunca.
                    if (-not $sv[0].Enabled) {
                        $script:bgWaits++
                        if ($script:bgWaits -le 200) { return }
                        # Con lo que dicen el mensaje y la cabecera del editor: sin eso, un fallo aqui no
                        # explicaba por que no se podia guardar.
                        $msg = @($forms | ForEach-Object { $_.Controls.Find('cvJobMsg', $true) } | Where-Object { $_ })
                        $cab = @($forms | ForEach-Object { $_.Controls.Find('cvJobHead', $true) } | Where-Object { $_ })
                        $t2.Stop()
                        $script:bgErr = ("Guardar job desactivado ({0} | {1})" -f $(if ($msg.Count) { $msg[0].Text } else { '' }), $(if ($cab.Count) { $cab[0].Text } else { '' }))
                        foreach ($fm in $forms) { $fm.Close() }
                        return
                    }
                    $sv[0].PerformClick()
                    $script:bgEdOpen = $false
                    return
                }
                $cl = @($forms | ForEach-Object { $_.Controls.Find('cvPrepClose', $true) } | Where-Object { $_ })
                if ($cl.Count -gt 0 -and "$($cl[0].Text)" -eq (Get-CvText -Key 'comun.cerrar')) {
                    $script:bgRows = (@($lst[0].Items | ForEach-Object { "{0}={1}" -f $_.Text, $_.SubItems[[int](Get-CvGuiCatalogIndex -Items (Get-CvPrepareColumns) -Key 'state')].Text }) -join ',')
                    $t2.Stop()
                    $cl[0].PerformClick()
                }
            } catch {
                $t2.Stop()
                $script:bgErr = "$_"
                foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
            }
        })
        $t2.Start()
        $nPrep2 = Show-CvPrepareWindow -Context $ctxJob -Files $pend2
        $t2.Stop()
        Assert-Eq   'En segundo plano: sin excepciones'           '' $script:bgErr
        Assert-Eq   'En segundo plano: un solo editor (el que pregunta)' 1 $script:bgEditors
        Assert-Eq   'En segundo plano: el 2o, preparado CON el editor del 1o abierto' (Get-CvText -Key 'prep.est.preparado') $script:bgWhile
        Assert-Eq   'En segundo plano: los dos preparados'        2 $nPrep2
        Assert-Eq   'En segundo plano: estado de las filas' ("Serie_4x01={0},Serie_4x02={0}" -f (Get-CvText -Key 'prep.est.preparado')) $script:bgRows
        $j1 = Get-Item -LiteralPath (Get-CvJobPath -Context $ctxJob -Name 'Serie_4x01')
        $j2 = Get-Item -LiteralPath (Get-CvJobPath -Context $ctxJob -Name 'Serie_4x02')
        # Y se ve en el disco: el job del SEGUNDO se escribio antes que el del primero.
        Assert-True 'En segundo plano: el 2o se guardo antes que el 1o' ($j2.LastWriteTime -le $j1.LastWriteTime)
    }
}

# ================================================================================================
Write-Host "`nGuiConvert - la lista sigue al archivo que se esta codificando" -ForegroundColor Cyan
# Con la cola larga, el archivo en curso se va por debajo de la zona visible y ya no se ve lo unico
# que se mueve. La lista tiene que moverse SOLA para dejarlo a la vista... salvo que te hayas ido tu
# a mirar otra parte, que entonces no puede dar tirones. Se monta una cola larga de verdad y se
# comprueba con el scroll REAL de la ventana (TopItem), no con la funcion pura.
if (-not $sta) {
    Write-Skip 'Ventana: seguir al que se codifica' 'el host no es STA (usa -Sta)'
} elseif (-not (Initialize-CvGui)) {
    Write-Skip 'Ventana: seguir al que se codifica' 'sin entorno grafico'
} else {
    # El unico que se codifica tiene que ser el ULTIMO de la lista (si no, ya se ve al abrir).
    Remove-Item -LiteralPath (Join-Path $ctx.Proceso 'Serie_1x02.lock') -Force -ErrorAction SilentlyContinue
    foreach ($i in 1..30) { [void](New-FakeVideo -Name ('Serie_5x{0:d2}' -f $i) -Kb 8) }
    [void](New-FakeVideo -Name 'Serie_9x99' -Kb 8)
    Set-Content -Path (Join-Path $ctx.Proceso 'Serie_9x99.job.json') -Value '{}' -Encoding UTF8
    New-FakeLock -Name 'Serie_9x99' -OwnerPid $PID      # este proceso hace de worker vivo
    Set-CvWorkerFile -Context $ctx -File 'Serie_9x99'
    # Ventana baja a proposito: asi caben pocas filas y el que se codifica queda fuera.
    [void](Save-CvGuiLayout -Context $ctx -Key 'cola' -Layout ([ordered]@{
        width     = 1000
        height    = 600
        maximized = $false
        split     = 300
        cols      = [ordered]@{
            file    = 240
            size    = 90
            state   = 130
            borders = 55
            audio   = 150
            worker  = 70
            prog    = 300
            eta     = 80
        }
    }))
    $script:foErr   = ''
    $script:foWaits = 0
    $script:foIdx   = -1
    $script:foFit   = 0
    $script:foRows  = 0
    $script:foTop1  = -1
    $script:foSee1  = $false
    $script:foTop2  = -1
    $script:foTop3  = -1
    $script:foTopBusy = -1
    $t4 = New-Object System.Windows.Forms.Timer
    $t4.Interval = 300
    $t4.Add_Tick({
        $fs = @([System.Windows.Forms.Application]::OpenForms)
        $lvs = $(if ($fs.Count -gt 0) { @($fs[0].Controls.Find('cvQueue', $true)) } else { @() })
        if ($lvs.Count -eq 0 -or $lvs[0].Items.Count -lt 31) {
            $script:foWaits++
            if ($script:foWaits -gt 60) { $t4.Stop(); $script:foErr = 'la ventana no llego a montarse'; $fs | ForEach-Object { $_.Close() } }
            return
        }
        $t4.Stop()
        try {
            $f  = $fs[0]
            $lv = $lvs[0]
            $script:foRows = $lv.Items.Count
            for ($k = 0; $k -lt $lv.Items.Count; $k++) { if ($lv.Items[$k].Text -eq 'Serie_9x99') { $script:foIdx = $k } }
            # Cuantas filas caben: se mide de la propia lista (igual que hace la ventana).
            $bt = $lv.Items[[int]$lv.TopItem.Index].Bounds
            $script:foFit = [int][Math]::Floor(($lv.ClientSize.Height - [int]$bt.Top) / [Math]::Max(1, [int]$bt.Height))
            # 1) Al abrir: la lista se ha movido sola y la fila en curso se VE entera.
            $script:foTop1 = [int]$lv.TopItem.Index
            $rb = $lv.Items[[int]$script:foIdx].Bounds
            $script:foSee1 = ([int]$rb.Top -ge 0 -and [int]$rb.Bottom -le [int]$lv.ClientSize.Height)
            # 2) Se pone a codificar OTRO archivo, arriba del todo... pero acabo de MARCAR una fila:
            # mientras estoy usando la lista no se puede mover (si no, un Ctrl/Mayus+clic acaba
            # seleccionando lo que no era).
            Remove-Item -LiteralPath (Join-Path $ctx.Proceso 'Serie_9x99.lock') -Force -ErrorAction SilentlyContinue
            New-FakeLock -Name 'Serie_1x02' -OwnerPid $PID
            Set-CvWorkerFile -Context $ctx -File 'Serie_1x02'
            $lv.Items[[int]$script:foIdx].Selected = $true      # tocar la lista (marca $st.Touch)
            $f.Controls.Find('cvRefresh', $true)[0].PerformClick()
            $script:foTopBusy = [int]$lv.TopItem.Index
            # 3) Y en cuanto la suelto (gui.queueFollowHoldSec), se va a por el archivo nuevo.
            $esperaHasta = [datetime]::UtcNow.AddSeconds(6)
            while ([datetime]::UtcNow -lt $esperaHasta -and [int]$lv.TopItem.Index -gt 2) {
                [System.Windows.Forms.Application]::DoEvents()
                Start-Sleep -Milliseconds 100
            }
            $script:foTop3 = [int]$lv.TopItem.Index
            # 4) Me voy YO al principio de la lista: el siguiente refresco NO puede devolverme.
            $lv.EnsureVisible(0)
            $f.Controls.Find('cvRefresh', $true)[0].PerformClick()
            $script:foTop2 = [int]$lv.TopItem.Index
            $f.Close()
        } catch {
            $script:foErr = "$_"
            foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
        }
    })
    $t4.Start()
    [void](Show-CvConvertWindow -Context $ctx -Root $tmpRoot -CfgPath $tmpCfg -CfgName 'config.json')
    Assert-Eq   'Seguir: ventana sin excepciones' '' $script:foErr
    if ($script:foFit -ge $script:foRows) {
        Write-Skip 'Ventana: seguir al que se codifica' ("caben las {0} filas: no hay scroll que probar" -f $script:foRows)
    } else {
        Assert-True 'Seguir: el que se codifica esta abajo del todo' ($script:foIdx -ge $script:foFit)
        Assert-True 'Seguir: al abrir, la lista se ha movido sola'   ($script:foTop1 -gt 0)
        Assert-True 'Seguir: y la fila en curso se ve entera'        $script:foSee1
        Assert-Eq   'Seguir: mientras la usas, no se mueve' $script:foTop1 $script:foTopBusy
        Assert-True 'Seguir: al soltarla, va al archivo nuevo'    ($script:foTop3 -le 2)
        Assert-Eq   'Seguir: si te vas tu, no te devuelve'        0  $script:foTop2
    }
    foreach ($i in 1..30) { Remove-Item -LiteralPath (Join-Path $ctx.Original ('Serie_5x{0:d2}.mkv' -f $i)) -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath (Join-Path $ctx.Original 'Serie_9x99.mkv') -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $ctx.Proceso 'Serie_9x99.lock') -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $ctx.Proceso 'Serie_9x99.job.json') -Force -ErrorAction SilentlyContinue
}


# ================================================================================================
Write-Host "`nEditar los jobs de varias filas a la vez" -ForegroundColor Cyan
# Tres archivos con jobs DISTINTOS (cada uno con su pista de audio y sus subtitulos). Se cambia en
# bloque una sola cosa y hay que comprobar las dos mitades: que cambia en todos, y que lo de cada
# uno sigue intacto.
foreach ($i in 1..3) {
    [void](New-FakeVideo -Name ('Serie_6x0{0}' -f $i) -Kb 8)
    $recB = ConvertTo-CvJobRecord -Context $ctx -File (Join-Path $ctx.Original ('Serie_6x0{0}.mkv' -f $i)) `
        -Prof (New-CvProfile -VideoEncoder 'libx265' -Crf 28 -AudioEncoder 'aac_coder' -AudioBitrate '128k') `
        -VideoIndex 0 -Crop ('1920:800:0:14{0}' -f $i) -Resize '1280:-2' -Hdr ($i -eq 2) `
        -AudioTracks @([pscustomobject]@{ Index = $i; Is51 = $false; Sync = (0.1 * $i); Lang = 'spa'; Default = $true }) `
        -Subtitles @(@{ index = $i; forced = $false })
    Write-CvJob -Context $ctx -Name ('Serie_6x0{0}' -f $i) -Job $recB
}
$bkRows = @(@(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.Name -match '^Serie_6x' })
Assert-Eq   'Bloque: los tres en cola' 3 @($bkRows | Where-Object { $_.State -eq 'queued' }).Count
# La regla de cuando es una accion EN BLOQUE: con una sola fila, no (para eso esta el editor normal).
Assert-Eq   'Bloque: con una fila no aplica' 0 @((Get-CvQueueBulkActions -Rows @($bkRows[0])).Edit).Count
Assert-Eq   'Bloque: con tres, las tres'     3 @((Get-CvQueueBulkActions -Rows $bkRows).Edit).Count
Assert-True 'Bloque: y lo dice en el menu'   ((Get-CvQueueBulkActions -Rows $bkRows).EditText -match 'los 3 jobs')
# Lo que se esta codificando NO se toca: el worker ya leyo su job.
$bkConCurso = @($bkRows + @(@(Get-CvQueueStatus -Context $ctx) | Where-Object { $_.State -eq 'working' }))
Assert-Eq   'Bloque: deja fuera lo que se codifica' 3 @((Get-CvQueueBulkActions -Rows $bkConCurso).Edit).Count

$bkRes = Set-CvJobsBulk -Context $ctx -Names @('Serie_6x01', 'Serie_6x02', 'Serie_6x03') -Changes @{ videoCopy = $true }
Assert-Eq   'Bloque: cambiados los tres' 3 ([int]$bkRes.Done)
Assert-Eq   'Bloque: ninguno fallo'      0 ([int]$bkRes.Failed)
foreach ($i in 1..3) {
    $jb = Read-CvJob -Context $ctx -Name ('Serie_6x0{0}' -f $i)
    Assert-Eq ('Bloque: {0} copia el video' -f $i)      $true ([bool]$jb.video.skip)
    Assert-Eq ('Bloque: {0} conserva su pista' -f $i)   $i    ([int]@(Get-CvJobAudioTracks $jb.audio)[0].Index)
    Assert-Eq ('Bloque: {0} conserva su retardo' -f $i) (0.1 * $i) ([double]@(Get-CvJobAudioTracks $jb.audio)[0].Sync)
    Assert-Eq ('Bloque: {0} conserva sus subtitulos' -f $i) 1 (@($jb.subtitles).Count)
    Assert-Eq ('Bloque: {0} conserva su recorte' -f $i) ('1920:800:0:14{0}' -f $i) "$($jb.video.crop)"
    Assert-Eq ('Bloque: {0} conserva su HDR' -f $i)     ($i -eq 2) ([bool]$jb.video.hdr)
}
# Un nombre que no existe se cuenta como fallo y no se lleva por delante a los demas.
$bkMal = Set-CvJobsBulk -Context $ctx -Names @('Serie_6x01', 'NoExiste_9x99') -Changes @{ crop = '' }
Assert-Eq   'Bloque: sigue con los demas' 1 ([int]$bkMal.Done)
Assert-Eq   'Bloque: y cuenta el que falla' 1 ([int]$bkMal.Failed)
Assert-Eq   'Bloque: recorte quitado' '' "$((Read-CvJob -Context $ctx -Name 'Serie_6x01').video.crop)"
Assert-Eq   'Bloque: al de al lado no le toca' '1920:800:0:142' "$((Read-CvJob -Context $ctx -Name 'Serie_6x02').video.crop)"
# Sin marcar nada no se escribe nada.
$bkNada = Set-CvJobsBulk -Context $ctx -Names @('Serie_6x02') -Changes @{}
Assert-Eq   'Bloque: sin nada marcado, no toca nada' 0 ([int]$bkNada.Done)

# --- La VENTANA de verdad: se marca 'Video -> Copiar' y se aplica (sin raton).
if (-not $sta) {
    Write-Skip 'Ventana: editar jobs en bloque' 'el host no es STA (usa -Sta)'
} elseif (-not (Initialize-CvGui)) {
    Write-Skip 'Ventana: editar jobs en bloque' 'sin entorno grafico'
} else {
    [void](Set-CvJobsBulk -Context $ctx -Names @('Serie_6x01', 'Serie_6x02', 'Serie_6x03') -Changes @{ videoCopy = $false })
    $script:bwErr   = ''
    $script:bwTry   = 0
    $script:bwApply0 = $null
    $script:bwApply1 = $null
    $script:bwList  = 0
    $script:bwMsg   = ''
    $tb = New-Object System.Windows.Forms.Timer
    $tb.Interval = 300
    $tb.Add_Tick({
        $script:bwTry++
        try {
            $w = @([System.Windows.Forms.Application]::OpenForms | Where-Object { $_.Name -eq 'cvJobBulk' })
            if ($w.Count -eq 0) {
                if ($script:bwTry -gt 40) { $tb.Stop(); $script:bwErr = 'no se abrio la ventana' }
                return
            }
            $tb.Stop()
            $f = $w[0]
            $script:bwList = $f.Controls.Find('cvBulkList', $true)[0].Items.Count
            # Sin marcar nada no se puede aplicar (no habria nada que hacer).
            $script:bwApply0 = [bool]$f.Controls.Find('cvBulkApply', $true)[0].Enabled
            $cmb = $f.Controls.Find('cvBulkVal_videoCopy', $true)[0]
            $cmb.SelectedIndex = 1                                      # 'Copiar (sin recodificar)'
            $f.Controls.Find('cvBulkChk_videoCopy', $true)[0].Checked = $true
            $script:bwApply1 = [bool]$f.Controls.Find('cvBulkApply', $true)[0].Enabled
            $script:bwMsg    = "$($f.Controls.Find('cvBulkMsg', $true)[0].Text)"
            $f.Controls.Find('cvBulkApply', $true)[0].PerformClick()
        } catch {
            $tb.Stop()
            $script:bwErr = "$_"
            foreach ($fm in @([System.Windows.Forms.Application]::OpenForms)) { $fm.Close() }
        }
    })
    $tb.Start()
    $bwHecho = Show-CvJobBulkWindow -Context $ctx -Names @('Serie_6x01', 'Serie_6x02', 'Serie_6x03')
    Assert-Eq   'Ventana bloque: sin excepciones' '' $script:bwErr
    Assert-Eq   'Ventana bloque: ensena los tres archivos' 3 $script:bwList
    Assert-Eq   'Ventana bloque: sin marcar nada no deja aplicar' $false $script:bwApply0
    Assert-True 'Ventana bloque: al marcar, se puede aplicar'     $script:bwApply1
    Assert-True 'Ventana bloque: dice lo que va a cambiar'        ($script:bwMsg.Contains((Get-CvText -Key 'bulk.sum.video' -Values @((Get-CvText -Key 'bulk.sum.copiar')))))
    Assert-True 'Ventana bloque: aplico'                          $bwHecho
    Assert-Eq   'Ventana bloque: los tres copian el video' 3 @(1..3 | Where-Object { [bool](Read-CvJob -Context $ctx -Name ('Serie_6x0{0}' -f $_)).video.skip }).Count
    Assert-Eq   'Ventana bloque: y cada uno con su pista' '1,2,3' ((@(1..3 | ForEach-Object { [int]@(Get-CvJobAudioTracks (Read-CvJob -Context $ctx -Name ('Serie_6x0{0}' -f $_)).audio)[0].Index })) -join ',')
}
foreach ($i in 1..3) {
    Remove-Item -LiteralPath (Join-Path $ctx.Original ('Serie_6x0{0}.mkv' -f $i)) -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $ctx.Proceso ('Serie_6x0{0}.job.json' -f $i)) -Force -ErrorAction SilentlyContinue
}

# ================================================================================================
Write-Host "`nLa lista de 'codificar solo estos' llega entera al worker" -ForegroundColor Cyan
# REGRESION de verdad: 'powershell -File' NO interpreta lo que le pasa, cada argumento llega como
# cadena literal. Con los nombres separados por comas el worker recibia UN solo nombre ('A,B,C'),
# no encontraba ninguno y se moria sin codificar nada: se veian arrancar los workers y ya. Aqui se
# abre un proceso DE VERDAD con los argumentos que arma la ventana y se mira que llegan los tres.
$onlyEco = Join-Path $tmpRoot 'eco-only.ps1'
Set-Content -Path $onlyEco -Encoding UTF8 -Value @(
    'param([string[]]$Only = @(), [switch]$WorkerOnly, [switch]$Unattended, [string]$Config = "")'
    ('Import-Module (Join-Path "{0}" "lib\WorkerCore.psm1") -Force -DisableNameChecking' -f $Root)
    '$n = @(Expand-CvOnlyList -Values $Only)'
    'Write-Output ("{0}|{1}" -f $n.Count, ($n -join ";"))'
)
$onlyNombres = @('Serie_1x01', 'Mi Serie 1x05', 'Peli_[2024], version larga')
$onlyArgv = @(Get-CvConvertWorkerArgs -Root $tmpRoot -Only $onlyNombres)
# Se cambia solo el script de destino: el resto de la linea es la que se usa de verdad.
$onlyArgv = @($onlyArgv | ForEach-Object { if ("$_" -like '*Convert.ps1*') { '"{0}"' -f $onlyEco } else { $_ } })
$onlySal = Join-Path $tmpRoot 'eco-only.txt'
[void](Start-Process -FilePath 'powershell.exe' -ArgumentList $onlyArgv -NoNewWindow -Wait -RedirectStandardOutput $onlySal)
$onlyLeido = "$(@(Get-Content -LiteralPath $onlySal -ErrorAction SilentlyContinue) -join '')".Trim()
Assert-Eq 'Only: llegan los tres nombres enteros' ("3|" + ($onlyNombres -join ';')) $onlyLeido
Remove-Item -LiteralPath $onlyEco, $onlySal -Force -ErrorAction SilentlyContinue

Remove-CvWorkerState -Context $ctx

} finally {
    foreach ($h in @($script:fakeLocks.Values)) { try { $h.Dispose() } catch { } }
    Remove-Item -Recurse -Force -LiteralPath $tmpRoot -ErrorAction SilentlyContinue
}

# ================================================================================================
$total = $script:pass + $script:fail
Write-Host ("`n{0}" -f ('=' * 48))
if ($script:fail -eq 0) {
    Write-Host ("OK  {0}/{1} casos de la cola pasados{2}." -f $script:pass, $total, $(if ($script:skip) { " ($($script:skip) saltados)" } else { '' })) -ForegroundColor Green
    exit 0
} else {
    Write-Host ("FALLO  {0}/{1} pasados, {2} fallidos." -f $script:pass, $total, $script:fail) -ForegroundColor Red
    exit 1
}
