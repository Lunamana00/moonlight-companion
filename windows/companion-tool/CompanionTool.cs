using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;

[assembly: AssemblyTitle("Moonlight Companion · Windows 部署与诊断")]
[assembly: AssemblyVersion("1.0.2.0")]
namespace MoonlightCompanionTool
{
    static class Program
    {
        public static readonly JavaScriptSerializer Json = new JavaScriptSerializer { MaxJsonLength = 4 * 1024 * 1024 };
        public static readonly string UserSid = WindowsIdentity.GetCurrent().User.Value;
        public static readonly string AgentRoot = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".moonlight-clipboard-sync");
        public static readonly HashSet<string> Actions = new HashSet<string> { "diagnose", "self-test", "install-ssh", "repair-firewall", "private-network", "deploy-agent", "start-agent", "restart-agent", "stop-agent", "import-key" };
        public static readonly HashSet<string> AdminActions = new HashSet<string> { "install-ssh", "repair-firewall", "private-network", "import-key" };
        [DllImport("kernel32.dll")] static extern bool AttachConsole(int process);
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
        public static string Resource(string name)
        {
            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
            using (var reader = new StreamReader(stream, Encoding.UTF8, true)) return reader.ReadToEnd();
        }
        public static Dictionary<string, object> Parse(string text) { return Json.Deserialize<Dictionary<string, object>>(text); }
        public static string S(IDictionary<string, object> obj, string key) { return obj.ContainsKey(key) && obj[key] != null ? Convert.ToString(obj[key]) : ""; }
        public static bool Ok(Dictionary<string, object> obj) { return obj.ContainsKey("ok") && Convert.ToBoolean(obj["ok"]); }
        public static bool Admin { get { return new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator); } }
        public static string Arg(string[] args, string name, string fallback)
        {
            int i = Array.IndexOf(args, name); return i >= 0 && i + 1 < args.Length ? args[i + 1] : fallback;
        }
        static int OpenElevatedGui()
        {
            var info = new ProcessStartInfo(Application.ExecutablePath) {
                UseShellExecute=true, Verb="runas", Arguments="--gui --expected-user-sid "+UserSid,
                WorkingDirectory=Path.GetDirectoryName(Application.ExecutablePath)
            };
            try { using(var process=Process.Start(info)) { return 0; } }
            catch(System.ComponentModel.Win32Exception ex) {
                if(ex.NativeErrorCode!=1223)throw;
                MessageBox.Show("已取消管理员授权。重新打开工具并允许 UAC 后即可进行完整诊断和部署。", "Moonlight Companion",MessageBoxButtons.OK,MessageBoxIcon.Information);
                return 1;
            }
        }
        public static string Execute(string action, Dictionary<string, object> request, Action<string> log)
        {
            if (!Actions.Contains(action)) throw new ArgumentException("未知命令：" + action);
            using (var runspace = RunspaceFactory.CreateRunspace())
            {
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.ReuseThread;
                runspace.Open();
                using (var ps = PowerShell.Create())
                {
                    ps.Runspace = runspace;
                    ps.Streams.Verbose.DataAdded += delegate(object sender, DataAddedEventArgs e) { log(ps.Streams.Verbose[e.Index].Message); };
                    ps.Streams.Warning.DataAdded += delegate(object sender, DataAddedEventArgs e) { log(ps.Streams.Warning[e.Index].Message); };
                    ps.AddScript(Resource("backend.ps1")).AddParameter("Action", action).AddParameter("RequestJson", Json.Serialize(request))
                        .AddParameter("AgentScript", Resource("agent.ps1")).AddParameter("AgentVbs", Resource("agent.vbs")).AddParameter("AgentCmd", Resource("agent.cmd"));
                    var result = ps.Invoke();
                    if (result.Count == 0) throw new InvalidOperationException(ps.Streams.Error.Count > 0 ? ps.Streams.Error[0].ToString() : "未返回结果。" );
                    string json = result[result.Count - 1].ToString(); Parse(json); return json;
                }
            }
        }
        public static string Elevated(string action, Dictionary<string, object> request, Action<string> log)
        {
            if (!AdminActions.Contains(action)) throw new ArgumentException("此命令无需系统权限。" );
            string pipeName = "MoonlightCompanionTool-" + Guid.NewGuid().ToString("N");
            var security = new PipeSecurity();
            security.SetAccessRuleProtection(true, false);
            security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(UserSid), PipeAccessRights.FullControl, AccessControlType.Allow));
            using (var pipe = new NamedPipeServerStream(pipeName, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 4096, 4096, security))
            {
                var response = Task.Run(() => {
                    pipe.WaitForConnection(); string result = null;
                    using (var reader = new StreamReader(pipe, Encoding.UTF8))
                    {
                        string line;
                        while ((line = reader.ReadLine()) != null)
                        {
                            if (line.Length > 4 * 1024 * 1024) throw new InvalidDataException("返回结果过大。" );
                            if (line.StartsWith("L:")) log(Encoding.UTF8.GetString(Convert.FromBase64String(line.Substring(2))));
                            if (line.StartsWith("R:")) result = line.Substring(2);
                        }
                    }
                    if (result == null) throw new IOException("管理员操作未返回结果。" );
                    return result;
                });
                var info = new ProcessStartInfo(Application.ExecutablePath);
                info.UseShellExecute = true; info.Verb = "runas";
                info.Arguments = "--worker " + action + " --pipe " + pipeName + " --request " + Convert.ToBase64String(Encoding.UTF8.GetBytes(Json.Serialize(request)));
                try
                {
                    using (var process = Process.Start(info))
                    {
                        process.WaitForExit();
                        if (!response.Wait(10000)) throw new IOException("管理员进程已退出，但未收到结果。" );
                        return response.GetAwaiter().GetResult();
                    }
                }
                catch { pipe.Dispose(); throw; }
            }
        }
        static int Worker(string[] args)
        {
            string action = Arg(args, "--worker", "");
            if (!AdminActions.Contains(action) || !Admin) return 2;
            string name = Arg(args, "--pipe", "");
            if (!Regex.IsMatch(name, "^MoonlightCompanionTool-[0-9a-f]{32}$")) return 2;
            using (var pipe = new NamedPipeClientStream(".", name, PipeDirection.Out))
            {
                pipe.Connect(15000);
                using (var writer = new StreamWriter(pipe, new UTF8Encoding(false)))
                {
                    writer.AutoFlush = true;
                    var request = Parse(Encoding.UTF8.GetString(Convert.FromBase64String(Arg(args, "--request", ""))));
                    string result = Execute(action, request, s => writer.WriteLine("L:" + Convert.ToBase64String(Encoding.UTF8.GetBytes(s))));
                    writer.WriteLine("R:" + result); return Ok(Parse(result)) ? 0 : 1;
                }
            }
        }
        [STAThread] static int Main(string[] args)
        {
            try
            {
                if (args.Contains("--worker")) return Worker(args);
                if (args.Contains("--expected-user-sid") && Arg(args,"--expected-user-sid","")!=UserSid)
                    throw new InvalidOperationException("UAC 使用了其他管理员账户。请使用要串流的 Windows 账户提升权限，以免将配置写入错误账户。" );
                if (args.Contains("--ui-self-test"))
                {
                    SetProcessDPIAware(); Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
                    string result = ToolWindow.TestUi(Arg(args,"--screenshot",""));
                    string output = Arg(args,"--output","");
                    if(output.Length>0)File.WriteAllText(output,result,new UTF8Encoding(false));
                    return 0;
                }
                if (args.Length > 0 && args[0] != "--gui")
                {
                    AttachConsole(-1);
                    if (args[0] == "--help" || args[0] == "help")
                    {
                        Console.WriteLine("Moonlight Companion Windows Tool 1.0.2\nCommands: " + string.Join(", ", Actions) + "\nOptions: --json --output FILE --autostart --interface-index N --public-key FILE\nSystem commands automatically request UAC. Diagnose is read-only.\nUse Start-Process -Wait -PassThru for reliable exit codes from PowerShell."); return 0;
                    }
                    var request = new Dictionary<string, object> { { "expectedSid", UserSid }, { "autostart", args.Contains("--autostart") } };
                    if (args.Contains("--interface-index")) request["interfaceIndex"] = Arg(args, "--interface-index", "");
                    if (args.Contains("--public-key")) request["publicKey"] = File.ReadAllText(Arg(args, "--public-key", ""));
                    Action<string> log=s=>{if(!args.Contains("--json"))Console.Error.WriteLine(s);};
                    string json = AdminActions.Contains(args[0])&&!Admin?Elevated(args[0],request,log):Execute(args[0],request,log);
                    string output = Arg(args, "--output", "");
                    if (output.Length > 0) File.WriteAllText(Path.GetFullPath(output), json, new UTF8Encoding(false));
                    Console.WriteLine(args.Contains("--json") ? json : Pretty(Parse(json)));
                    return Ok(Parse(json)) ? (args[0] == "diagnose" && Convert.ToInt32(Parse(json)["errors"]) > 0 ? 3 : 0) : 1;
                }
                if(!Admin)return OpenElevatedGui();
                SetProcessDPIAware(); Application.EnableVisualStyles(); Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new ToolWindow()); return 0;
            }
            catch (Exception ex)
            {
                string errorOutput=Arg(args,"--output","");
                if(errorOutput.Length>0)try { File.WriteAllText(Path.GetFullPath(errorOutput),Json.Serialize(new {ok=false,message=ex.GetBaseException().ToString()}),new UTF8Encoding(false)); } catch { }
                if (args.Length > 0 && args[0]!="--gui") { AttachConsole(-1); Console.Error.WriteLine(ex.GetBaseException().Message); }
                else MessageBox.Show(ex.GetBaseException().Message, "Moonlight Companion", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }
        public static string Pretty(Dictionary<string, object> obj)
        {
            if (!obj.ContainsKey("checks")) return S(obj, "message");
            var text = new StringBuilder();
            foreach (Dictionary<string, object> check in (IEnumerable)obj["checks"])
                text.AppendLine("[" + S(check,"state") + "] " + S(check,"title")).AppendLine(S(check,"detail")).AppendLine(S(check,"remedy")).AppendLine();
            return text.ToString();
        }
    }
    class ToolWindow : Form
    {
        readonly Color Ink = Color.FromArgb(25, 39, 62), Blue = Color.FromArgb(51, 101, 225), Muted = Color.FromArgb(95, 110, 132);
        readonly TabControl tabs = new TabControl();
        readonly ListView checks = new ListView();
        readonly TextBox details = new TextBox(), publicKey = new TextBox(), logBox = new TextBox();
        readonly Label summary = new WrapLabel(), connection = new WrapLabel(), busyText = new WrapLabel();
        readonly ComboBox networks = new ComboBox();
        readonly CheckBox autostart = new CheckBox(), identifiers = new CheckBox();
        readonly ProgressBar progress = new ProgressBar();
        readonly List<Button> actions = new List<Button>();
        Dictionary<string, object> diagnosis;
        readonly System.Windows.Forms.Timer logTimer = new System.Windows.Forms.Timer();
        long logOffset; string lastLogPath; bool busy, closing;
        readonly string livePath = Path.Combine(Program.AgentRoot, "windows-agent.log");
        public ToolWindow(bool testMode=false)
        {
            SuspendLayout();
            AutoScaleMode=AutoScaleMode.None;
            Text = "Moonlight Companion · Windows 部署与诊断 1.0.2"+(Program.Admin?" · 管理员":"");
            BackColor = Color.FromArgb(243, 246, 251); ForeColor = Ink;
            Font = new Font("Microsoft YaHei UI", 10F); StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(1360, 960); MinimumSize = new Size(860, 670);
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            var layout = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=3, Padding=new Padding(18,12,18,8) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize)); layout.RowStyles.Add(new RowStyle(SizeType.Percent,100)); layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(layout);
            var header = new TableLayoutPanel { Dock=DockStyle.Top, AutoSize=true, AutoSizeMode=AutoSizeMode.GrowAndShrink, ColumnCount=1, RowCount=2, Margin=new Padding(0,0,0,8) };
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            header.RowStyles.Add(new RowStyle(SizeType.AutoSize));header.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            header.Controls.Add(new WrapLabel { Text="◔  Moonlight Companion", Font=new Font(Font.FontFamily,21,FontStyle.Bold), ForeColor=Ink, Dock=DockStyle.Top, AutoSize=true, Margin=new Padding(0,0,0,3) },0,0);
            header.Controls.Add(new WrapLabel { Text="Windows 部署与诊断   /   首次配置 · 连接修复 · 辅助服务", ForeColor=Muted, Dock=DockStyle.Top, AutoSize=true, Margin=new Padding(0) },0,1);
            layout.Controls.Add(header,0,0);
            tabs.Dock=DockStyle.Fill; tabs.Font=Font; tabs.Padding=new Point(16,7); layout.Controls.Add(tabs,0,1);
            BuildOverview(); BuildDeploy(); BuildKeys(); BuildConsole();
            var footer = new TableLayoutPanel { Dock=DockStyle.Top, AutoSize=true, AutoSizeMode=AutoSizeMode.GrowAndShrink, ColumnCount=2, RowCount=1, Padding=new Padding(0,8,0,4), MinimumSize=new Size(0,36) };
            footer.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100)); footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,160));
            busyText.Dock=DockStyle.Top;busyText.AutoSize=true;busyText.Margin=Padding.Empty; busyText.TextAlign=ContentAlignment.MiddleLeft; busyText.ForeColor=Muted; busyText.Text="就绪 · 所有辅助服务端口保持仅本机访问";
            progress.Dock=DockStyle.Fill; progress.Style=ProgressBarStyle.Marquee; progress.Visible=false;
            footer.Controls.Add(busyText,0,0); footer.Controls.Add(progress,1,0); layout.Controls.Add(footer,0,2);
            if(!testMode)
            {
                // Clamp after DPI scaling, keeping the complete window and taskbar
                // accessible on smaller desktops and centering on the active screen.
                Load += delegate {
                    var area=Screen.FromPoint(Cursor.Position).WorkingArea;
                    var available=new Size(Math.Max(1,area.Width-32),Math.Max(1,area.Height-32));
                    MinimumSize=new Size(Math.Min(MinimumSize.Width,available.Width),Math.Min(MinimumSize.Height,available.Height));
                    Size=new Size(Math.Min(Width,available.Width),Math.Min(Height,available.Height));
                    StartPosition=FormStartPosition.Manual;
                    Location=new Point(area.Left+(area.Width-Width)/2,area.Top+(area.Height-Height)/2);
                };
                Shown += async delegate { await Run("diagnose", false); };
            }
            FormClosing += delegate(object sender, FormClosingEventArgs e) {
                if (busy) { e.Cancel=true; MessageBox.Show(this,"操作尚在进行，请等待完成后关闭。","正在执行",MessageBoxButtons.OK,MessageBoxIcon.Information); return; }
                closing=true; logTimer.Stop();
            };
            logTimer.Interval=1000; logTimer.Tick += delegate { TailLog(); }; if(!testMode)logTimer.Start();
            // Scale the completed control tree once. Scaling while constructing
            // nested tables produces inconsistent geometry on high-DPI desktops.
            AutoScaleDimensions=new SizeF(96F,96F);AutoScaleMode=AutoScaleMode.Dpi;
            ResumeLayout(true);
        }
        TabPage Page(string title)
        {
            var page=new TabPage(title) { BackColor=Color.White, Padding=new Padding(12) }; tabs.TabPages.Add(page); return page;
        }
        Label Caption(string text, int height)
        {
            return new WrapLabel { Text=text, Dock=DockStyle.Top, AutoSize=true, ForeColor=Muted, AutoEllipsis=false, Padding=new Padding(0,3,0,2), Margin=new Padding(0,2,0,5) };
        }
        Button Button(string text, EventHandler click, bool primary)
        {
            var b=new Button { Text=text, AutoSize=true, MinimumSize=new Size(110,38), Padding=new Padding(10,4,10,4), FlatStyle=FlatStyle.Flat, Cursor=Cursors.Hand, Margin=new Padding(0,4,10,4), BackColor=primary?Blue:Color.FromArgb(237,242,250), ForeColor=primary?Color.White:Ink };
            b.FlatAppearance.BorderSize=0; b.Click+=click; actions.Add(b); return b;
        }
        FlowLayoutPanel Row() { return new FlowLayoutPanel { Dock=DockStyle.Top, AutoSize=true, AutoSizeMode=AutoSizeMode.GrowAndShrink, WrapContents=true, Margin=new Padding(0,0,0,4) }; }
        TableLayoutPanel Stack(TabPage page, params int[] rows)
        {
            var p=new TableLayoutPanel { Dock=DockStyle.Fill, RowCount=rows.Length, ColumnCount=1, Margin=Padding.Empty };
            p.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            foreach(int height in rows)p.RowStyles.Add(height==0?new RowStyle(SizeType.Percent,100):new RowStyle(SizeType.AutoSize));
            page.AutoScroll=true;
            if(!rows.Contains(0)) { p.Dock=DockStyle.Top;p.AutoSize=true;p.AutoSizeMode=AutoSizeMode.GrowAndShrink; }
            else { p.MinimumSize=new Size(0,410); }
            page.Controls.Add(p); return p;
        }
        void BuildOverview()
        {
            var p=Stack(Page("概览与诊断"),55,50,0,170,54);
            summary.Text="正在检查这台 Windows 电脑…"; summary.Dock=DockStyle.Top;summary.AutoSize=true; summary.Font=new Font(Font.FontFamily,16,FontStyle.Bold); summary.Padding=new Padding(0,4,0,4); p.Controls.Add(summary,0,0);
            var row=Row(); row.Controls.Add(Button("重新诊断",async delegate { await Run("diagnose",false); },true));
            row.Controls.Add(Button("导出诊断报告",delegate { ExportReport(); },false));
            identifiers.Text="报告保留主机名与地址"; identifiers.AutoSize=true; identifiers.Margin=new Padding(8,13,0,0); row.Controls.Add(identifiers); p.Controls.Add(row,0,1);
            checks.Dock=DockStyle.Fill; checks.View=View.Details; checks.FullRowSelect=true; checks.MultiSelect=false; checks.HideSelection=false; checks.BorderStyle=BorderStyle.FixedSingle;
            checks.ShowItemToolTips=true;
            checks.Columns.Add("状态",85); checks.Columns.Add("检查项目",230); checks.Columns.Add("结果摘要",580);
            checks.SelectedIndexChanged+=delegate { if(checks.SelectedItems.Count>0) { var c=(Dictionary<string,object>)checks.SelectedItems[0].Tag; details.Text=Program.S(c,"detail")+"\r\n\r\n建议："+Program.S(c,"remedy"); } };
            checks.Resize+=delegate { FitCheckColumns(); };
            p.Controls.Add(checks,0,2);
            details.Dock=DockStyle.Top; details.Height=145;details.MinimumSize=new Size(0,100); details.Multiline=true; details.ReadOnly=true; details.ScrollBars=ScrollBars.Vertical; details.BorderStyle=BorderStyle.None; details.BackColor=Color.FromArgb(246,248,252); details.ForeColor=Ink; details.Margin=new Padding(0,12,0,0); p.Controls.Add(details,0,3);
            connection.Dock=DockStyle.Top;connection.AutoSize=true; connection.ForeColor=Muted; connection.Padding=new Padding(0,8,0,4); p.Controls.Add(connection,0,4);
        }
        void BuildDeploy()
        {
            var p=Stack(Page("部署与修复"),75,56,70,56,100,60,56,100);
            p.Controls.Add(Caption("首次使用：先安装 SSH，再部署辅助服务；使用密钥认证时再导入 Mac 公钥。\n系统操作会请求 Windows 管理员权限；诊断不会自行更改网络或防火墙。",75),0,0);
            var ssh=Row(); ssh.Controls.Add(Button("安装 / 修复 SSH",async delegate { await ConfirmRun("install-ssh","安装 Windows OpenSSH Server（缺少时），将 sshd 设为自动启动并启动。已有 SSH 配置会保留；可能需要联网或重启。",true); },true));
            ssh.Controls.Add(Button("修复局域网 SSH 规则",async delegate { await ConfirmRun("repair-firewall","创建允许 SSH 的入站规则：仅专用 / 域网络，来源仅限 LocalSubnet。不会开放公共网络或辅助服务端口。",true); },false)); p.Controls.Add(ssh,0,1);
            p.Controls.Add(Caption("可信局域网的网络类型\n当网卡为“公共”而 SSH 规则仅允许“专用”时，Mac 会连接超时。仅更改你信任的连接。",70),0,2);
            var net=Row(); networks.DropDownStyle=ComboBoxStyle.DropDownList; networks.Width=490; networks.Margin=new Padding(0,10,10,0); net.Controls.Add(networks);
            net.Controls.Add(Button("设为专用网络",async delegate {
                if(networks.SelectedItem==null) return;
                await ConfirmRun("private-network","将此连接设为专用网络：\n"+networks.SelectedItem+"\n\n这会启用该网卡上的专用网络规则。请确认这是你信任的网络。",true);
            },false)); p.Controls.Add(net,0,3);
            p.Controls.Add(Caption("当前用户的辅助服务\n包含剪贴板、文件传输和输入辅助；需要登录 Windows 桌面。已有配置会保留。\n部署会短暂停止辅助功能；不会关闭 Sunshine 或 Moonlight 串流。",100),0,4);
            var install=Row(); install.Controls.Add(Button("部署 / 更新辅助服务",async delegate { await ConfirmRun("deploy-agent","为当前 Windows 用户部署内置辅助服务并启动。已有设置会保留，正在进行的剪贴板 / 文件传输会短暂中断。",false); },true));
            autostart.Text="登录 Windows 后自动启动"; autostart.Checked=true; autostart.AutoSize=true; autostart.Margin=new Padding(6,14,0,0); install.Controls.Add(autostart); p.Controls.Add(install,0,5);
            var manage=Row(); manage.Controls.Add(Button("启动辅助服务",async delegate { await Run("start-agent",false); },false));
            manage.Controls.Add(Button("重启辅助服务",async delegate { await ConfirmRun("restart-agent","重启当前用户的辅助服务，剪贴板与文件传输会短暂中断。",false); },false));
            manage.Controls.Add(Button("停止辅助服务",async delegate { await ConfirmRun("stop-agent","停止当前用户的辅助服务。Moonlight 串流会继续，剪贴板 / 文件传输会暂停。",false); },false)); p.Controls.Add(manage,0,6);
            p.Controls.Add(Caption("互联网连接：在路由器或 VPN 中配置到这台电脑的 SSH 通道，并在 Mac 端填写外网地址和映射端口。此工具不会自动配置路由器、NAT 或开放公网；本机诊断也不能代替从 Mac 发起的连接测试。",90),0,7);
        }
        void BuildKeys()
        {
            var p=Stack(Page("导入 Mac 公钥"),130,50,0,58,100);
            p.Controls.Add(Caption("将 Mac 的 SSH 公钥导入到当前 Windows 账户。支持选择 .pub 文件或粘贴一行 OpenSSH 公钥。\n在 Mac 上查看：cat ~/.ssh/id_ed25519.pub（也可使用你已有连接的其他 .pub 文件）\n工具会检查 sshd 的有效 AuthorizedKeysFile，处理管理员账户的特殊路径、去重并设置权限。\n只接受公钥；不要粘贴密码或私钥。",130),0,0);
            var row=Row(); row.Controls.Add(Button("选择公钥文件…",delegate {
                using(var dialog=new OpenFileDialog { Filter="SSH 公钥 (*.pub)|*.pub|所有文件 (*.*)|*.*",Title="选择 Mac SSH 公钥" })
                    if(dialog.ShowDialog(this)==DialogResult.OK) { var file=new FileInfo(dialog.FileName); if(file.Length>32768){ MessageBox.Show(this,"文件过大，不像 SSH 公钥。"); return; } publicKey.Text=File.ReadAllText(file.FullName); }
            },false)); p.Controls.Add(row,0,1);
            publicKey.Multiline=true; publicKey.Dock=DockStyle.Fill;publicKey.MinimumSize=new Size(0,90); publicKey.BorderStyle=BorderStyle.FixedSingle; publicKey.BackColor=Color.FromArgb(246,248,252); publicKey.ScrollBars=ScrollBars.Both; publicKey.Font=new Font("Consolas",11); publicKey.MaxLength=32768; p.Controls.Add(publicKey,0,2);
            var apply=Row(); apply.Controls.Add(Button("验证并导入公钥",async delegate {
                if(string.IsNullOrWhiteSpace(publicKey.Text)) { MessageBox.Show(this,"请先选择或粘贴 Mac 的 SSH 公钥。"); return; }
                await ConfirmRun("import-key","将该公钥加入当前用户有效的 SSH 公钥文件，并按 OpenSSH 要求设置文件权限。已有密钥会保留。\n\n不会更改密码认证设置。",true);
            },true)); p.Controls.Add(apply,0,3);
            p.Controls.Add(Caption("导入后在 Mac 测试：ssh Windows用户名@Windows地址\n如果使用自定义端口：ssh -p 端口 Windows用户名@Windows地址\n首次连接应核对主机指纹；成功后再让 Mac Companion 使用同一连接。",100),0,4);
        }
        void BuildConsole()
        {
            var p=Stack(Page("日志与控制台"),45,0,55);
            p.Controls.Add(Caption("实时显示工具操作与辅助服务日志。可以拖选、Ctrl+A、Ctrl+C；选择或滚动查看时暂停自动追尾。",45),0,0);
            logBox.Dock=DockStyle.Fill;logBox.MinimumSize=new Size(0,100); logBox.Multiline=true; logBox.ReadOnly=true; logBox.WordWrap=false; logBox.ScrollBars=ScrollBars.Both;
            logBox.Font=new Font("Microsoft YaHei UI",9.5F); logBox.BackColor=Color.FromArgb(20,29,46); logBox.ForeColor=Color.FromArgb(215,228,248); logBox.MaxLength=0;
            p.Controls.Add(logBox,0,1);
            var row=Row(); row.Controls.Add(Button("打开日志目录",delegate { if(Directory.Exists(Program.AgentRoot)) Process.Start("explorer.exe",Program.AgentRoot); else MessageBox.Show(this,"尚未部署辅助服务，日志目录还不存在。"); },false));
            row.Controls.Add(Button("复制全部",delegate { if(logBox.TextLength>0) Clipboard.SetText(logBox.Text); },false));
            row.Controls.Add(Button("保存控制台…",delegate { SaveConsole(); },false));
            row.Controls.Add(Button("清空视图",delegate { logBox.Clear(); },false)); p.Controls.Add(row,0,2);
            var menu=new ContextMenuStrip(); menu.Items.Add("复制",null,delegate { logBox.Copy(); }); menu.Items.Add("全选",null,delegate { logBox.SelectAll(); }); logBox.ContextMenuStrip=menu;
        }
        async Task ConfirmRun(string action,string text,bool elevate)
        {
            if(MessageBox.Show(this,text,"确认操作",MessageBoxButtons.OKCancel,MessageBoxIcon.Information)!=DialogResult.OK)return;
            await Run(action,elevate);
        }
        async Task Run(string action,bool elevate)
        {
            if(busy)return; busy=true;
            foreach(var button in actions)button.Enabled=false;
            networks.Enabled=false; autostart.Enabled=false; publicKey.ReadOnly=true; progress.Visible=true;
            busyText.Text=action=="diagnose"?"正在诊断…":"正在执行 "+action+"；请等待完成";
            Log("▶ "+action);
            var request=new Dictionary<string,object> { {"expectedSid",Program.UserSid},{"autostart",autostart.Checked} };
            if(networks.SelectedItem is NetworkItem)request["interfaceIndex"]=((NetworkItem)networks.SelectedItem).Index;
            if(action=="import-key")request["publicKey"]=publicKey.Text;
            try
            {
                string json=await Task.Run(()=>elevate&&!Program.Admin?Program.Elevated(action,request,Log):Program.Execute(action,request,Log));
                var result=Program.Parse(json);
                if(!Program.Ok(result))throw new InvalidOperationException(Program.S(result,"message"));
                if(action=="diagnose")ShowDiagnosis(result);
                else
                {
                    Log(Program.S(result,"message"));
                    if(action=="import-key")publicKey.Clear();
                    var follow=await Task.Run(()=>Program.Execute("diagnose",new Dictionary<string,object>(),Log));
                    ShowDiagnosis(Program.Parse(follow)); tabs.SelectedIndex=0;
                }
                busyText.Text="完成 · "+DateTime.Now.ToString("HH:mm:ss");
            }
            catch(Exception ex)
            {
                string message=ex.GetBaseException().Message;
                if(ex.GetBaseException() is System.ComponentModel.Win32Exception && ((System.ComponentModel.Win32Exception)ex.GetBaseException()).NativeErrorCode==1223)message="已取消管理员授权，未执行该操作。";
                Log("错误："+message); busyText.Text="操作未完成 · 查看控制台详情";
                if(action=="diagnose")summary.Text="诊断未完成，请查看控制台";
                else MessageBox.Show(this,message,"操作未完成",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            }
            finally
            {
                busy=false; progress.Visible=false;
                foreach(var button in actions)button.Enabled=true;
                networks.Enabled=true; autostart.Enabled=true; publicKey.ReadOnly=false;
            }
        }
        void ShowDiagnosis(Dictionary<string,object> result)
        {
            diagnosis=result;
            int errors=Convert.ToInt32(result["errors"]), warnings=Convert.ToInt32(result["warnings"]);
            summary.Text=errors==0?"已完成检查 · 未发现阻断项":"发现 "+errors+" 项需要处理";
            summary.ForeColor=errors==0?Color.FromArgb(22,126,97):Color.FromArgb(186,65,58);
            checks.BeginUpdate(); checks.Items.Clear();
            foreach(Dictionary<string,object> c in (IEnumerable)result["checks"])
            {
                string state=Program.S(c,"state");
                var item=new ListViewItem(state=="ok"?"正常":state=="error"?"需处理":"待确认");
                item.ForeColor=state=="ok"?Color.FromArgb(22,126,97):state=="error"?Color.FromArgb(186,65,58):Color.FromArgb(155,109,23);
                item.SubItems.Add(Program.S(c,"title")); item.SubItems.Add(Program.S(c,"detail").Replace("\r","").Replace("\n"," · ")); item.Tag=c; checks.Items.Add(item);
                item.ToolTipText=Program.S(c,"title")+"\r\n"+Program.S(c,"detail");
            }
            checks.EndUpdate();
            FitCheckColumns();
            if(checks.Items.Count>0){ var first=checks.Items.Cast<ListViewItem>().FirstOrDefault(i=>Program.S((Dictionary<string,object>)i.Tag,"state")=="error")??checks.Items[0]; first.Selected=true; }
            networks.Items.Clear();
            foreach(Dictionary<string,object> n in (IEnumerable)result["networks"])
                networks.Items.Add(new NetworkItem { Index=Convert.ToInt32(n["index"]),Text=Program.S(n,"name")+" ["+Program.S(n,"index")+"] · "+Program.S(n,"category") });
            if(networks.Items.Count>0)networks.SelectedIndex=0;
            connection.Text="SSH 用户："+Program.S(result,"user")+"    ·    端口："+string.Join(", ",((IEnumerable)result["sshPorts"]).Cast<object>())+"    ·    点击检查项查看原因和修复建议";
            Log("诊断完成："+errors+" 个需处理项，"+warnings+" 个待确认项。" );
        }
        void FitCheckColumns()
        {
            if(checks.Columns.Count<3)return;
            checks.Columns[0].Width=Math.Max(70,TextRenderer.MeasureText("待确认",checks.Font).Width+22);
            int width=TextRenderer.MeasureText("检查项目",checks.Font).Width;
            foreach(ListViewItem item in checks.Items)width=Math.Max(width,TextRenderer.MeasureText(item.SubItems[1].Text,checks.Font).Width);
            checks.Columns[1].Width=width+28;
            checks.Columns[2].Width=Math.Max(260,checks.ClientSize.Width-checks.Columns[0].Width-checks.Columns[1].Width-24);
            networks.DropDownWidth=Math.Max(networks.Width,networks.Items.Cast<object>().Select(n=>TextRenderer.MeasureText(n.ToString(),networks.Font).Width+40).DefaultIfEmpty(0).Max());
        }
        // A table cell supplies the available width. Measure wrapped text using that
        // width instead of fixed pixel heights, including under Windows DPI scaling.
        class WrapLabel : Label
        {
            public override Size GetPreferredSize(Size proposedSize)
            {
                int width=proposedSize.Width;
                if(width<=1||width==int.MaxValue)width=Parent==null?600:Math.Max(1,Parent.ClientSize.Width-Parent.Padding.Horizontal-Margin.Horizontal);
                return base.GetPreferredSize(new Size(width,0));
            }
        }
        void Log(string text)
        {
            if(closing||IsDisposed)return;
            if(InvokeRequired){ BeginInvoke(new Action<string>(Log),text); return; }
            AppendLog("["+DateTime.Now.ToString("HH:mm:ss")+"] "+text+Environment.NewLine);
        }
        [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr handle,int message,IntPtr wParam,IntPtr lParam);
        [DllImport("user32.dll")] static extern bool GetScrollInfo(IntPtr handle,int bar,ref ScrollInfo info);
        [StructLayout(LayoutKind.Sequential)] struct ScrollInfo { public uint Size,Mask; public int Min,Max; public uint Page; public int Pos,Track; }
        void AppendLog(string text)
        {
            int start=logBox.SelectionStart, length=logBox.SelectionLength;
            var scroll=new ScrollInfo { Size=(uint)Marshal.SizeOf(typeof(ScrollInfo)),Mask=0x17 };
            GetScrollInfo(logBox.Handle,1,ref scroll);
            bool follow=length==0 && scroll.Pos+scroll.Page>=scroll.Max-2;
            int first=(int)SendMessage(logBox.Handle,0xCE,IntPtr.Zero,IntPtr.Zero);
            SendMessage(logBox.Handle,0xB,IntPtr.Zero,IntPtr.Zero);
            try
            {
                logBox.AppendText(text);
                if(follow){ logBox.Select(logBox.TextLength,0); logBox.ScrollToCaret(); }
                else { logBox.Select(start,length); int now=(int)SendMessage(logBox.Handle,0xCE,IntPtr.Zero,IntPtr.Zero); SendMessage(logBox.Handle,0xB6,IntPtr.Zero,new IntPtr(first-now)); }
            }
            finally { SendMessage(logBox.Handle,0xB,new IntPtr(1),IntPtr.Zero); logBox.Invalidate(); }
        }
        void TailLog()
        {
            try
            {
                if(!File.Exists(livePath))return;
                using(var file=new FileStream(livePath,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete))
                {
                    if(lastLogPath!=livePath||file.Length<logOffset){logOffset=Math.Max(0,file.Length-256*1024);lastLogPath=livePath;}
                    if(file.Length==logOffset)return;
                    file.Seek(logOffset,SeekOrigin.Begin);
                    using(var reader=new StreamReader(file,Encoding.UTF8,true,4096,true))
                    {
                        string text=reader.ReadToEnd(); logOffset=file.Position;
                        // Never split a UTF-8 character when starting at a bounded tail.
                        if(text.Length>0)AppendLog(text.TrimStart('\uFEFF','\uFFFD'));
                    }
                }
            }
            catch(IOException) { }
            catch(UnauthorizedAccessException) { }
        }
        void ExportReport()
        {
            if(diagnosis==null){ MessageBox.Show(this,"请先完成诊断。");return; }
            using(var dialog=new SaveFileDialog { Filter="诊断报告 (*.txt)|*.txt", FileName="Companion-diagnosis-"+DateTime.Now.ToString("yyyyMMdd-HHmmss")+".txt" })
            {
                if(dialog.ShowDialog(this)!=DialogResult.OK)return;
                string text="Moonlight Companion Windows Tool 1.0.2\r\n"+Program.S(diagnosis,"timestamp")+"\r\n\r\n"+Program.Pretty(diagnosis);
                if(!identifiers.Checked)
                {
                    string profile=Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                    text=Regex.Replace(text,Regex.Escape(profile),"%USERPROFILE%",RegexOptions.IgnoreCase);
                    foreach(string field in new[]{"user","sid","computer"}) { string value=Program.S(diagnosis,field); if(value.Length>0)text=Regex.Replace(text,Regex.Escape(value),"[已隐藏]",RegexOptions.IgnoreCase); }
                    text=Regex.Replace(text,@"(?<!\d)(?:\d{1,3}\.){3}\d{1,3}(?!\d)","[IP]");
                    text=Regex.Replace(text,@"\bS-1-5-(?:\d+-)*\d+\b","[SID]");
                }
                File.WriteAllText(dialog.FileName,text,new UTF8Encoding(true)); Log("诊断报告已导出；不包含 SSH 密钥或剪贴板内容。" );
            }
        }
        void SaveConsole()
        {
            using(var dialog=new SaveFileDialog { Filter="日志 (*.txt)|*.txt",FileName="Companion-console.txt" })
                if(dialog.ShowDialog(this)==DialogResult.OK)File.WriteAllText(dialog.FileName,logBox.Text,new UTF8Encoding(true));
        }
        class NetworkItem { public int Index; public string Text; public override string ToString(){return Text;} }
        static void AssertTextFits(Control control)
        {
            if(!control.Visible)return;
            var label=control as Label;
            if(label!=null&&!string.IsNullOrEmpty(label.Text))
            {
                var preferred=label.GetPreferredSize(new Size(label.Width,0));
                if(label.Height+1<preferred.Height)throw new Exception("文字高度被裁切："+label.Text+" actual="+label.Size+" preferred="+preferred);
                if(label.Parent!=null&&label.Bottom>label.Parent.ClientSize.Height-label.Parent.Padding.Bottom+1)
                    throw new Exception("文字超出容器："+label.Text+" bounds="+label.Bounds+" parent="+label.Parent.ClientSize);
                bool scrollable=false;
                for(Control parent=label.Parent;parent!=null;parent=parent.Parent)
                {
                    var scroller=parent as ScrollableControl;
                    if(scroller!=null&&scroller.AutoScroll){scrollable=true;break;}
                }
                if(!scrollable)
                {
                    Form form=label.FindForm();
                    if(form!=null)
                    {
                        var origin=form.PointToClient(label.PointToScreen(Point.Empty));
                        if(origin.Y+label.Height>form.ClientSize.Height)throw new Exception("文字超出主窗口："+label.Text);
                    }
                }
            }
            foreach(Control child in control.Controls)AssertTextFits(child);
        }
        internal static string TestUi(string screenshot)
        {
            var tests=new List<string>();
            using(var form=new ToolWindow(true))
            {
                form.StartPosition=FormStartPosition.Manual;form.Location=new Point(-32000,-32000);form.ShowInTaskbar=false;
                form.Show();
                foreach(var size in new[]{new Size(1360,960),new Size(1080,770),new Size(860,670),new Size(1400,900)})
                {
                    form.ClientSize=size;
                    for(int i=0;i<form.tabs.TabPages.Count;i++)
                    {
                        form.tabs.SelectedIndex=i; form.PerformLayout(); Application.DoEvents();
                        var page=form.tabs.TabPages[i];
                        if(page.ClientSize.Width<700 || page.ClientSize.Height<350)throw new Exception("布局空间不足："+size+" / "+page.Text);
                        foreach(var button in form.actions.Where(b=>b.Parent!=null && b.Parent.Parent!=null && page.Contains(b)))
                            if(button.Width<70||button.Height<30)throw new Exception("按钮尺寸不足："+button.Text);
                        AssertTextFits(form);
                    }
                    tests.Add("layout "+size.Width+"x"+size.Height);
                }
                form.tabs.SelectedIndex=3; form.PerformLayout();
                form.AppendLog("alpha beta gamma\r\n");form.logBox.Select(6,4);form.AppendLog("new log line\r\n");
                if(form.logBox.SelectedText!="beta")throw new Exception("新日志破坏了文本选择。");
                tests.Add("selection preserved while appending logs");
                var fixture=Program.Parse("{\"ok\":true,\"timestamp\":\"test\",\"user\":\"test-user\",\"sshPorts\":[2222],\"networks\":[],\"errors\":1,\"warnings\":0,\"checks\":[{\"id\":\"firewall\",\"title\":\"SSH 防火墙与网络类型\",\"state\":\"error\",\"detail\":\"以太网为 Public，而 SSH 规则仅允许 Private。\",\"remedy\":\"检查网络类型与 SSH 防火墙规则。\"}]}");
                form.ShowDiagnosis(fixture);
                if(form.checks.Items.Count!=1||!form.summary.Text.Contains("1"))throw new Exception("诊断结果未显示。");
                tests.Add("diagnosis rendering");
                form.ClientSize=new Size(1360,960);form.PerformLayout();Application.DoEvents();
                if(screenshot.Length>0)for(int tab=0;tab<form.tabs.TabPages.Count;tab++)
                {
                    form.tabs.SelectedIndex=tab;form.PerformLayout();Application.DoEvents();
                    string imagePath=tab==0?screenshot:Path.Combine(Path.GetDirectoryName(screenshot),Path.GetFileNameWithoutExtension(screenshot)+"-"+tab+".png");
                    using(var bitmap=new Bitmap(form.Width,form.Height)){form.DrawToBitmap(bitmap,new Rectangle(0,0,bitmap.Width,bitmap.Height));bitmap.Save(imagePath,System.Drawing.Imaging.ImageFormat.Png);}
                }
                form.closing=true;form.logTimer.Stop();
            }
            foreach(float scale in new[]{1.25F,1.5F,1.75F,2F})
            using(var form=new ToolWindow(true))
            {
                form.AutoScaleMode=AutoScaleMode.None;
                form.StartPosition=FormStartPosition.Manual;form.Location=new Point(-32000,-32000);form.ShowInTaskbar=false;
                form.Scale(new SizeF(scale,scale));
                form.ClientSize=new Size((int)(860*scale),(int)(670*scale));form.Show();
                for(int tab=0;tab<form.tabs.TabPages.Count;tab++)
                {
                    form.tabs.SelectedIndex=tab;form.PerformLayout();Application.DoEvents();AssertTextFits(form);
                    if(screenshot.Length>0)
                    {
                        string path=Path.Combine(Path.GetDirectoryName(screenshot),"scale-"+(int)(scale*100)+"-"+tab+".png");
                        using(var bitmap=new Bitmap(form.Width,form.Height)){form.DrawToBitmap(bitmap,new Rectangle(0,0,bitmap.Width,bitmap.Height));bitmap.Save(path,System.Drawing.Imaging.ImageFormat.Png);}
                    }
                }
                tests.Add("wrapped text at "+(int)(scale*100)+"% simulated scaling");
                form.closing=true;form.logTimer.Stop();
            }
            return Program.Json.Serialize(new {ok=true,action="ui-self-test",passed=tests});
        }
    }
}
