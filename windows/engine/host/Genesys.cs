using System;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Management.Automation;
using System.Management.Automation.Runspaces;

[assembly: AssemblyTitle("Genesys")]
[assembly: AssemblyProduct("Genesys")]
[assembly: AssemblyDescription("Genesys")]
[assembly: AssemblyCompany("Genesys")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

// Маленький хост: запускает Genesys.ps1 внутри собственного процесса Genesys.exe,
// чтобы в диспетчере задач и на панели задач не было PowerShell.
static class Program
{
    static void Log(string text)
    {
        try
        {
            string d = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Genesys");
            Directory.CreateDirectory(d);
            File.AppendAllText(Path.Combine(d, "error.log"), "[" + DateTime.Now + "] host: " + text + "\r\n");
        }
        catch (Exception) { }
    }

    [STAThread]
    static int Main(string[] args)
    {
        int code = 0;
        try
        {
            string script = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Genesys.ps1");
            InitialSessionState iss = InitialSessionState.CreateDefault();
            iss.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
            iss.ApartmentState = ApartmentState.STA;
            iss.ThreadOptions = PSThreadOptions.UseCurrentThread;
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                rs.Open();
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    ps.AddCommand(script);
                    foreach (string a in args) ps.AddArgument(a);
                    ps.Invoke();
                }
            }
        }
        catch (Exception ex)
        {
            Log(ex.ToString());
            code = 1;
        }
        Environment.Exit(code);
        return code;
    }
}
