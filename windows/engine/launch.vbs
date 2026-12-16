Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
a = ""
For Each x In WScript.Arguments
  If LCase(x) <> "--direct" Then a = a & " " & x
Next

Function TaskMatchesDir(taskName, targetDir)
  TaskMatchesDir = False
  On Error Resume Next
  Dim svc, root, task, act, full
  Set svc = CreateObject("Schedule.Service")
  svc.Connect
  Set root = svc.GetFolder("\")
  Set task = root.GetTask(taskName)
  If Err.Number <> 0 Then Exit Function
  For Each act In task.Definition.Actions
    full = LCase(act.Path & " " & act.Arguments)
    If InStr(full, LCase(targetDir & "\")) > 0 Then
      TaskMatchesDir = True
      Exit Function
    End If
  Next
End Function

' Normal launch: run scheduled task GenesysRun only if it points to this folder (no UAC).
If a = "" Then
  If TaskMatchesDir("GenesysRun", dir) Then
    On Error Resume Next
    rc = sh.Run("schtasks.exe /Run /TN GenesysRun", 0, True)
    If Err.Number = 0 Then
      If rc = 0 Then WScript.Quit 0
    End If
    On Error GoTo 0
  End If
End If

' Direct launch from current folder (Genesys.exe if compiled, otherwise PowerShell).
If fso.FileExists(dir & "\Genesys.exe") Then
  sh.Run """" & dir & "\Genesys.exe""" & a, 0, False
Else
  sh.Run "powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\Genesys.ps1""" & a, 0, False
End If
