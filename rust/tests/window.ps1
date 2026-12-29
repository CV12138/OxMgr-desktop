#Requires -Version 7.2
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$zip = "$root\release\OxMgr-Desktop-Candidate-win-x64.zip"
$expected = (Get-Content -LiteralPath "$zip.sha256" -Raw).Split(' ')[0]
if ((Get-FileHash -LiteralPath $zip).Hash -ne $expected) {throw 'ZIP hash mismatch'}
$lab = New-Item -ItemType Directory -Path "$root\.lab" -Force
Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
public static class CandidateDesktop {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
    struct Startup {
        public int cb;
        public string lpReserved, lpDesktop, lpTitle;
        public int x,y,xs,ys,cx,cy,fill,flags;
        public short show,cbReserved2;
        public IntPtr lpReserved2,stdin,stdout,stderr;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Info {public IntPtr process,thread; public int id,tid;}
    [DllImport("user32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    public static extern IntPtr CreateDesktop(string name,IntPtr device,IntPtr dev,int flags,uint access,IntPtr sa);
    [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern bool CreateProcess(string program,string args,IntPtr a,IntPtr b,bool inherit,int flags,IntPtr env,string cwd,ref Startup st,out Info pi);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("user32.dll")] public static extern bool PostThreadMessage(int id,uint m,IntPtr w,IntPtr l);
    delegate bool EnumWindow(IntPtr window,IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumDesktopWindows(IntPtr desktop,EnumWindow callback,IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window,out int processId);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr window,StringBuilder text,int length);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    public static string Title(IntPtr desktop,int pid) {
        string result = null;
        EnumDesktopWindows(desktop, (w,l) => {
            int id;
            GetWindowThreadProcessId(w,out id);
            if (id!=pid || !IsWindowVisible(w)) return true;
            var title=new StringBuilder(512);
            GetWindowText(w,title,512);
            if (title.ToString().StartsWith("OxMgr Desktop")) result=title.ToString();
            return true;
        },IntPtr.Zero);
        return result;
    }
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h,uint ms);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h,out int code);
    public static int[] Launch(string desktop,string file,string path,bool wait) {
        var st=new Startup();
        st.cb=Marshal.SizeOf(st);
        st.lpDesktop=desktop;
        Info pi;
        if (!CreateProcess(file,null,IntPtr.Zero,IntPtr.Zero,false,0x08000000,IntPtr.Zero,path,ref st,out pi))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        int code=-1;
        if (wait && WaitForSingleObject(pi.process,8000)==0) GetExitCodeProcess(pi.process,out code);
        CloseHandle(pi.process);
        CloseHandle(pi.thread);
        return new int[]{pi.id,pi.tid,code};
    }
}
"@
$dir = "$lab\窗口验收 $([guid]::NewGuid().ToString('N'))"
Expand-Archive -LiteralPath $zip -DestinationPath $dir
$exe = "$dir\OxMgrDesktop.exe"
$desktop = 'OxMgrCandidate' + [guid]::NewGuid().ToString('N')
function Get-CandidatePorts { Get-NetTCPConnection -State Listen | Where-Object LocalPort -in 47930,47931 }
if (Get-CandidatePorts) {throw 'Ports occupied'}
$desk = [CandidateDesktop]::CreateDesktop($desktop,0,0,0,0x1ff,0)
if ($desk -eq 0) {throw 'No isolated desktop'}
$first = $null
try {
    $startup = [CandidateDesktop]::Launch($desktop,$exe,$dir,$false)
    $first = Get-Process -Id $startup[0]
    $null = $first.Handle
    $title = $null
    $ready = $false
    for ($i=0; $i -lt 80 -and !$first.HasExited; $i++) {
        $first.Refresh()
        $image = $first.Path
        if ($image -and $image -ne $exe) {throw 'Unexpected executable'}
        if ($image -eq $exe -and (Test-Path "$dir\state\update-checked") -and (Test-Path "$dir\WebView2\EBWebView")) {
            $title = [CandidateDesktop]::Title($desk,$first.Id)
            if ($title) {
                $ready = $true
                break
            }
        }
        Start-Sleep -Milliseconds 300
    }
    if (!$ready -or $first.HasExited) {throw "Window $($first.Id) is not ready in $dir"}
    Write-Output "$title PID $($first.Id)"
    $ports=@(Get-CandidatePorts)
    if ($ports.Count -ne 2 -or $ports[0].OwningProcess -ne $ports[1].OwningProcess) {throw 'No verified daemon'}
    $owner=Get-Process -Id $ports[0].OwningProcess
    if ($owner.Path -ne $exe) {throw 'Different daemon'}
    $second = [CandidateDesktop]::Launch($desktop,$exe,$dir,$true)
    Write-Output "Duplicate exit code $($second[2])"
    if ($second[2] -ne 0) {throw 'Duplicate window remained or failed'}
    if ($first.HasExited -or (Get-CandidatePorts | Where-Object OwningProcess -ne $owner.Id)) {throw 'Lost first instance'}
    Write-Output "PASS no args, hidden desktop window, WebView2 data, update stamp, same-daemon duplicate launch"
} catch {
    Write-Warning "Window test failed at line $($_.InvocationInfo.ScriptLineNumber) in $dir. $($_.Exception.Message)"
    throw
} finally {
    if ($first -and !$first.HasExited -and $first.Path -eq $exe) {
        for ($i=0; $i -lt 6 -and !$first.HasExited; $i++) {
            [void][CandidateDesktop]::PostThreadMessage($startup[1],0x12,0,0)
            if ($first.WaitForExit(1000)) {break}
        }
        if (!$first.HasExited) { Write-Warning "Window $($first.Id) still alive in $dir" }
    }
    $ports=@(Get-CandidatePorts)
    if ($ports.Count -eq 2 -and $ports[0].OwningProcess -eq $ports[1].OwningProcess) {
        $owner=Get-Process -Id $ports[0].OwningProcess
        if ($owner.Path -eq $exe) {
            $cli=Start-Process -WindowStyle Hidden -FilePath $exe -WorkingDirectory $dir -ArgumentList 'daemon','stop' -PassThru
            if (!$cli.WaitForExit(9000) -or $cli.ExitCode -or !$owner.WaitForExit(5000)) {throw 'Unexpected daemon status'}
        }
    }
    [void][CandidateDesktop]::CloseDesktop($desk)
    if ((Get-Process -Name OxMgrDesktop -ErrorAction SilentlyContinue|Where-Object Path -eq $exe) -or (Get-CandidatePorts)) {throw 'Test did not exit'}
    Write-Output 'PASS isolated window closed and empty daemon stopped'
}
