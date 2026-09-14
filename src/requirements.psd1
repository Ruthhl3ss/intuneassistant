# This function app intentionally uses no PowerShell module dependencies.
# Graph calls go through Invoke-RestMethod/Invoke-WebRequest only (see docs/ARCHITECTURE.md, C1) —
# no Microsoft.Graph.* SDK, no Az.* modules.
@{}
