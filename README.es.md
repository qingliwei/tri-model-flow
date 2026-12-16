# tri-model-flow

[简体中文](README.md) · [English](README.en.md) · [日本語](README.ja.md) · **Español**

Coordina Claude Code, Antigravity y Codex desde una sola sesión de agente. Claude Code y Antigravity investigan por separado, Antigravity implementa y prueba los cambios, y Codex revisa el plan y el código. El coordinador reúne los resultados, comprueba los criterios de aceptación y solicita las correcciones necesarias. El flujo de trabajo se define en [SKILL.md](SKILL.md).

## Requisitos

- Windows y PowerShell 7 (`pwsh.exe`). Para clonar desde GitHub también necesitas Git y acceso de lectura al repositorio.
- Instala las herramientas que requiera tu modo e inicia sesión en ellas: Claude Code (`claude`), Antigravity (`agy`) y Codex (`codex`). En los modos predeterminado e independiente, el puente usa los ejecutables nativos de Claude y Codex para Windows. Si tu instalación difiere de la estructura de npm que detecta el script, consulta cómo el [puente de CLI](scripts/cli_bridge.ps1) localiza los ejecutables.
- Para usar Orca, abre el proyecto en tu instancia local y comprueba que los agentes necesarios pueden iniciarse en ese espacio de trabajo. Ejecuta `orca agent installed --environment local --json` para ver los agentes que Orca reconoce. Si está definida la variable `ORCA_CLI_COMMAND`, el script da prioridad a ese ejecutable.

## Instalación

Abre PowerShell 7 y clona el repositorio en el directorio compartido de skills. Si ya tienes una instalación, comprueba qué copia carga tu agente y sigue las instrucciones de actualización.

```powershell
$skillDir = Join-Path $env:USERPROFILE '.agents/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $skillDir) | Out-Null
git clone https://github.com/qingliwei/tri-model-flow.git $skillDir
```

Codex y las versiones actuales de Antigravity pueden detectar el skill en el directorio compartido. Claude Code usa `~/.claude/skills`. En Windows puedes crear un enlace de directorio (*junction*) para que lea la misma copia. Si ya existe una copia en `~/.gemini/config/skills/tri-model-flow`, comprueba si Antigravity está dando prioridad a esa instalación.

```powershell
$claudeSkillDir = Join-Path $env:USERPROFILE '.claude/skills/tri-model-flow'
New-Item -ItemType Directory -Force (Split-Path -Parent $claudeSkillDir) | Out-Null
if (-not (Test-Path -LiteralPath $claudeSkillDir)) {
    New-Item -ItemType Junction -Path $claudeSkillDir -Target $skillDir | Out-Null
}
```

Abre una sesión nueva tras la instalación. Si has configurado otra ubicación para los skills, añade el directorio compartido a la configuración de búsqueda o coloca el repositorio entero en el directorio que usa tu agente.

## Uso

Abre el proyecto en Orca. En Claude Code o Antigravity, invoca `/tri-model-flow` y describe la tarea. En Codex, usa `$tri-model-flow` o pide al agente que use el skill por su nombre.

```text
Usa tri-model-flow en modo ligero para arreglar el cuadro de búsqueda.
Al borrar la búsqueda debe volver a aparecer la lista completa y deben pasar las pruebas pertinentes.
Puedes implementar los cambios siguiendo un plan breve que cumpla estos criterios.
```

| Modo | Cómo se ejecuta | Cuándo usarlo |
| --- | --- | --- |
| `Orca` (predeterminado) | Orca inicia los agentes de Antigravity. Claude y Codex usan el puente de CLI en modo de solo lectura. | Para planificar y revisar en modo de solo lectura dentro de Orca. |
| `Native` | Todas las etapas delegadas se ejecutan con agentes de Orca y sus permisos. | Para ver todos los agentes en Orca. |
| `Standalone` | La sesión de Antigravity se encarga de investigar e implementar. Claude y Codex usan el puente de CLI en modo de solo lectura. | Para trabajar en una ventana independiente de Antigravity. |

Indica el modo en tu solicitud. En el flujo completo, el coordinador reúne los resultados en un plan, te pide que lo confirmes y luego pasa a la revisión del plan y a la implementación. Puedes autorizarlo de antemano a implementar el plan. El modo ligero omite la planificación en paralelo y la revisión del plan, y pasa a la implementación, las pruebas, la revisión interna y la revisión final del código.

El [script de etapas](scripts/run_stage.ps1) asigna las tareas y el [script de validación](scripts/review_gate.ps1) comprueba los informes con el [esquema de revisión](references/codex-review-schema.json). El coordinador sigue el [flujo de trabajo](SKILL.md) si fallan pruebas obligatorias, faltan evidencias o se agotan las rondas de revisión con problemas pendientes. Las notas de la tarea, los registros y los datos de sesión se guardan en un directorio temporal fuera del proyecto.

## Actualización y solución de problemas

- Para actualizar una instalación hecha con Git, ejecuta `git pull --ff-only` en el directorio donde se clonó el repositorio y abre una sesión nueva. Los enlaces de directorio apuntan a esa misma copia.
- Si el agente no detecta el skill, comprueba que `SKILL.md`, `scripts/` y `references/` estén en el nivel superior del directorio de instalación. Comprueba si el agente ha cargado otra copia con el mismo nombre.
- Si el puente de CLI no se inicia, comprueba con `pwsh -NoProfile -Command '$PSVersionTable.PSVersion'` que se está usando PowerShell 7. Verifica la instalación y el inicio de sesión de Claude y Codex.
- Si Orca no consigue asignar una tarea, revisa `*.receipt.json` y el mensaje de error para saber si la tarea ya se inició. En una ventana independiente de Antigravity, selecciona `Standalone` explícitamente.
- Si falla la validación del informe, abre el archivo `*.invalid.json` indicado en el error. Si se guardó el identificador de sesión, el coordinador puede añadir `-Resume` para corregir el informe en la misma ronda.

Consulta la [documentación de orquestación de Orca](https://orca.dev/docs/cli/orchestration) para conocer el funcionamiento de los agentes, los comprobantes y los mensajes.
