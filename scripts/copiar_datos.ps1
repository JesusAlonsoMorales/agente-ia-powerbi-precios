# Copia los CSV del Proyecto Júpiter (carpeta compartida de Google Drive) a una carpeta local
# para que la base de datos de Docker pueda leerlos. Solo LEE de Drive; solo ESCRIBE en n8n-local\powerbi\datos.
# Lo ejecuta la tarea programada "n8n - copiar datos Proyecto Jupiter" (cada día a las 7:30).
$ErrorActionPreference = 'Stop'
$raiz = Get-ChildItem 'G:\RUTA\A\LA\CARPETA_COMPARTIDA' -Directory |
    Where-Object { $_.Name -like '*Proyecto J*piter*' } | Select-Object -First 1
if (-not $raiz) { throw 'No encuentro la carpeta compartida del Proyecto Júpiter (¿Google Drive abierto?)' }
$origen  = Join-Path $raiz.FullName 'data\final'
$destino = Join-Path $PSScriptRoot 'datos'
New-Item -ItemType Directory -Force $destino | Out-Null
$archivos = 'fact_precios.csv', 'dim_producto.csv', 'dim_categoria_principal.csv', 'dim_supermercado.csv', 'cesta_precios.csv'
# /XO: no sobrescribe si la copia local es más reciente; robocopy solo copia lo que ha cambiado.
robocopy $origen $destino $archivos /XO /R:2 /W:5 /NP /NJH /NJS | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy falló con código $LASTEXITCODE" }
# Compras de muestra Eat&Go (solo se usan agregadas)
robocopy (Join-Path $raiz.FullName 'data\raw') $destino 'df_compras_100000.csv' /XO /R:2 /W:5 /NP /NJH /NJS | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy (compras) falló con código $LASTEXITCODE" }
"$(Get-Date -Format s) copia OK (robocopy $LASTEXITCODE)" | Add-Content (Join-Path $PSScriptRoot 'copiar_datos.log')
exit 0
