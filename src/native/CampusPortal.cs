using System;
using System.IO;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Web.Script.Serialization;
using Microsoft.Web.WebView2.Core;

namespace AHU.CampusNetwork {
    // A new private WebView per attempt. Only the portal's own JS implements
    // the form encoding. No credentials, response bodies or URLs on stdout.
    internal sealed class CampusPortal : Form {
        const string Home = "http://172.16.253.3/";
        const string Login = "http://172.16.253.3:803/eportal/portal/login";
        readonly bool inspect, fixture, online, rehearse, pipeTest;
        readonly string folder = Path.Combine(Path.GetTempPath(), "AHU-Web-" + Guid.NewGuid().ToString("N"));
        System.Diagnostics.Process browser;
        CoreWebView2Environment env;
        CoreWebView2Controller controller;
        CoreWebView2 web;
        bool armed, sent, done;
        string terminalResult;
        int requests;
        string ip, index;
        readonly Timer timer = new Timer();
        static int exitCode = 1;

        [STAThread]
        static int Main(string[] args) {
            if (args.Length != 1 || (args[0] != "-CheckPage" && args[0] != "-CheckForm" && args[0] != "-Login" &&
                args[0] != "-SelfTest" && args[0] != "-SelfTestOnline" && args[0] != "-SelfTestPipe")) return 2;
            try {
                foreach (string key in new[] { "WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", "WEBVIEW2_USER_DATA_FOLDER",
                        "WEBVIEW2_BROWSER_EXECUTABLE_FOLDER", "WEBVIEW2_PIPE_FOR_SCRIPT_DEBUGGER" })
                    Environment.SetEnvironmentVariable(key, null);
                string arch = !Environment.Is64BitProcess ? "x86" :
                    Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") == "ARM64" ? "arm64" : "x64";
                CoreWebView2Environment.SetLoaderDllFolderPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, arch));
                using (var window = new CampusPortal(args[0])) {
                    try { Application.Run(window); }
                    finally { window.ReleaseProfile(); }
                }
            } catch { Console.WriteLine("PortalUnavailable"); }
            return exitCode;
        }
        // Edge keeps its files open briefly. The parent already received the result.
        void ReleaseProfile() {
            if (browser!=null) {
                try { browser.WaitForExit(8500); } catch (InvalidOperationException) {}
                browser.Dispose();
            }
            for (int i=0;i<10 && Directory.Exists(folder);i++) {
                try {
                    if ((File.GetAttributes(folder) & FileAttributes.ReparsePoint)!=0) return;
                    Directory.Delete(folder,true);
                    return;
                } catch (IOException) {} catch (UnauthorizedAccessException) {}
                System.Threading.Thread.Sleep(100);
            }
        }
        CampusPortal(string mode) {
            fixture = mode.StartsWith("-SelfTest", StringComparison.Ordinal);
            pipeTest = mode == "-SelfTestPipe";
            inspect = mode == "-CheckPage";
            rehearse = mode == "-CheckForm";
            online = mode == "-SelfTestOnline";
            ShowInTaskbar = false;
            FormBorderStyle = FormBorderStyle.None;
            Opacity = 0;
            Width = 1060;
            Height = 780;
            timer.Tick += (s,e) => Finish(terminalResult ?? (sent ? "NoReply" : "PageTimeout"));
            Shown += Start;
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        bool SameRoute() {
            if (fixture || inspect) return true;
            try {
                var route = new WindowsCampusRouteProvider().GetRoute();
                return route.IsPhysicalAdapter && route.OperationalStatus == 1 &&
                    route.SourceIPv4 == ip && route.InterfaceIndex.ToString() == index;
            } catch { return false; }
        }
        void Finish(string result) {
            if (done) return;
            done = true;
            timer.Stop();
            Console.WriteLine(result);
            Console.Out.Flush();
            exitCode = 0;
            BeginInvoke(new Action(Close));
        }
        protected override void OnFormClosed(FormClosedEventArgs e) {
            timer.Dispose();
            if (controller != null) controller.Close();
            base.OnFormClosed(e);
        }
        static bool IsResource(Uri u) {
            return u.Scheme == "http" && u.Host == "172.16.253.3" && u.UserInfo.Length == 0 &&
                (u.Port == 80 || u.Port == 803);
        }
        void Respond(CoreWebView2WebResourceRequestedEventArgs e, int status, string body, string type) {
            e.Response = env.CreateWebResourceResponse(new MemoryStream(Encoding.UTF8.GetBytes(body)),
                status, status == 200 ? "OK" : "Blocked", "Content-Type: " + type + "\r\nCache-Control: no-store");
        }
        void Resource(object sender, CoreWebView2WebResourceRequestedEventArgs e) {
            Uri u;
            if (!Uri.TryCreate(e.Request.Uri, UriKind.Absolute, out u) || !IsResource(u) || e.Request.Method != "GET") {
                Respond(e,403,"","text/plain"); return;
            }
            bool login = u.GetLeftPart(UriPartial.Path) == Login;
            if (login) {
                if (rehearse) {
                    // Dry run: always terminate this request here, even if the page initiates it itself.
                    Respond(e,403,"","text/plain");
                    if (armed && !done) Finish(u.Query.Length > 20 ? "FormIntercepted" : "Unsupported");
                    return;
                }
                if (!armed || inspect || sent || done || web.Source != Home) {
                    Respond(e,403,"","text/plain"); return;
                }
                sent = true; requests++;
                Console.WriteLine("Submitted");
                Console.Out.Flush();
                if (fixture) {
                    bool correct = u.Query == "?fixture=ok";
                    Respond(e,200,correct ? "window.testOk();" : "window.testBad();","application/javascript");
                }
                return;
            }
            // No redirects, alternate login, automatic logout or third-party targets.
            if (sent && !done && !fixture && !rehearse && u.Port==803 &&
                (System.Text.RegularExpressions.Regex.IsMatch(u.AbsolutePath,
                    @"^/eportal/extern/[a-zA-Z0-9_-]+/[a-zA-Z0-9_-]+/pc_[23]\.js$") ||
                    u.AbsolutePath=="/eportal/portal/err_code")) return;
            if (armed || u.AbsolutePath.IndexOf("login",StringComparison.OrdinalIgnoreCase)>=0 ||
                u.AbsolutePath.IndexOf("logout",StringComparison.OrdinalIgnoreCase)>=0) {
                Respond(e,403,"","text/plain"); return;
            }
            if (fixture) {
                if (u.AbsoluteUri == Home) Respond(e,200,FixturePage(),"text/html");
                else Respond(e,403,"","text/plain");
            }
        }

        string FixturePage() {
            return (online ? "" : "<form><input name=DDDDD><input type=password name=upass></form>") +
                @"<script>var page={login_method:1,portal_api:'http://172.16.253.3:803/eportal/portal/'},
                  term={ip:'127.0.0.1',online:" + (online ? "{result:1}" : "null") + @",accountPrefix:0},
                  jsVersion='fixture',login={login_portal:function(ok,bad){
                    window.testOk=function(){ok({result:1,msg:'  \u6821\u65b9 OK+&\nLine 2.  '})};
                    window.testBad=function(){bad({result:0,ret_code:1,msg:'\u8ba4\u8bc1\u5931\u8d25 [E-12]'})};
                    let tag=document.createElement('script');
                    let valid=this.prefixAccount==='sample+id@example.com' && this.form.upass.value==='p&\\\'!\u5bc6\u7801';
                    tag.src=page.portal_api+'login?fixture='+(valid?'ok':'bad'); document.head.appendChild(tag);
                  }};</script>";
        }

        const string Ready = @"(()=>{
            if(location.href!=='http://172.16.253.3/' || typeof page==='undefined' || typeof term==='undefined' ||
                typeof login==='undefined' || typeof login.login_portal!=='function' || typeof jsVersion==='undefined') return 'Loading';
            if(page.portal_api!=='http://172.16.253.3:803/eportal/portal/' || Number(page.login_method)!==1) return 'Unsupported';
            if(document.querySelector('input[name=captcha]') || Number(page.enable_login_verify)>0) return 'Challenge';
            if(document.querySelector('input[name=DDDDD]') && document.querySelector('input[name=upass]')) return 'Ready';
            if(term.online && Number(term.online.result)===1) return 'Online';
            return 'Loading';
        })()";
        const string Submit = @"(x=>{
            if(location.href!=='http://172.16.253.3/' || term.ip!==x.ip || window.__ahuStarted) return 'Unsafe';
            window.__ahuStarted=true;
            let user=document.querySelector('input[name=DDDDD]'), pass=document.querySelector('input[name=upass]');
            if(!user || !pass) {
                if(!term.online || Number(term.online.result)!==1) return 'Unsupported';
                user=document.createElement('input'); pass=document.createElement('input'); pass.type='password';
            }
            user.value=x.user; pass.value=x.password;
            login.form={DDDDD:user,upass:pass};
            login.account=user.value;
            login.prefixAccount=(Number(term.accountPrefix)===1?',0,':'')+user.value;
            window.__ahuResult='Pending';
            const report=r=>{
                if(window.__ahuResult!=='Pending')return;
                window.__ahuResult=(!r || ![0,1,'0','1','ok'].includes(r.result))?'NoReply':
                String(r.ret_code)==='2'?'AlreadyOnline':
                ((r.result===1 || r.result==='1' || r.result==='ok')?'Accepted':
                ((r.result===0 || r.result==='0') && /^\d{1,4}$/.test(String(r.ret_code))?'Rejected':'NoReply'));
                window.__ahuRaw=r && typeof r.msg==='string'?r.msg:'';
                if(!r || typeof page.render!=='function')return;
                const ok=[1,'1','ok'].includes(r.result);
                // Follow the portal's own desktop result template and localization.
                // In alert mode the page prints msg directly, including ret_code=2.
                if(!ok && (term.auth_failed_prompt==1 || r.self_auth_url || r.self_auth_url2 ||
                           r.apg_data || (r.over_mac_list && r.over_mac_list.length)))return;
                if(!ok && (typeof error==='undefined' || typeof error.showMsg!=='function'))return;
                const selector=ok?'[data-localize$="".common.successlogin""]':'#message';
                const before=document.querySelector(selector);
                window.__ahuRead=()=>{
                    const node=document.querySelector(selector);
                    return node && node!==before ? node.innerText : '';
                };
                page.kind=ok?'pc_3':'pc_2';
                page.render(()=>{if(!ok){error.portalErr=r;error.showMsg();}});
            };
            try{login.login_portal(report, report);}finally{user.value='';pass.value='';}
            return 'Started';
        })";
        async Task<string> ReadMessage() {
            // Use a JSON decoder, not Trim, for quotes, whitespace, newlines and non-ASCII text.
            var json = new JavaScriptSerializer();
            for(int i=0;i<20 && !done;i++){
                string encoded=await web.ExecuteScriptAsync("window.__ahuRead ? window.__ahuRead() : window.__ahuRaw");
                string message=json.Deserialize<string>(encoded);
                if (!String.IsNullOrWhiteSpace(message)) return message;
                if(await Run("typeof window.__ahuRead")!="function") break;
                await Task.Delay(80);
            }
            if (done) return "";
            return json.Deserialize<string>(await web.ExecuteScriptAsync("window.__ahuRaw"));
        }
        async Task<string> Run(string js) {
            string value = await web.ExecuteScriptAsync(js);
            return value.Trim('"');
        }
        async void Start(object sender, EventArgs args) {
            try {
                int timeout = 15;
                if (pipeTest || (!inspect && !fixture && !rehearse)) {
                    string[] init = Console.ReadLine().Split('|');
                    if (init.Length != 3 || !Int32.TryParse(init[2],out timeout)) { Finish("InvalidInput");return; }
                    ip=init[0];index=init[1];
                    if(!SameRoute()){Finish("RouteChanged");return;}
                }
                timer.Interval = Math.Min(60,Math.Max(1,timeout))*1000;
                timer.Start();
                var options = new CoreWebView2EnvironmentOptions("--no-proxy-server --disable-background-networking --disable-sync");
                env = await CoreWebView2Environment.CreateAsync(null,folder,options);
                if(done)return;
                var settings = env.CreateCoreWebView2ControllerOptions();
                settings.IsInPrivateModeEnabled = true;
                controller = await env.CreateCoreWebView2ControllerAsync(Handle,settings);
                if(done)return;
                controller.Bounds=ClientRectangle;
                web=controller.CoreWebView2;
                browser=System.Diagnostics.Process.GetProcessById((int)web.BrowserProcessId);
                web.Settings.AreDevToolsEnabled=false;
                web.Settings.IsPasswordAutosaveEnabled=false;
                web.Settings.IsGeneralAutofillEnabled=false;
                web.Settings.AreDefaultScriptDialogsEnabled=false;
                web.Settings.IsWebMessageEnabled=false;
                web.Settings.AreHostObjectsAllowed=false;
                web.PermissionRequested += (s,e)=> e.State=CoreWebView2PermissionState.Deny;
                web.DownloadStarting += (s,e)=> e.Cancel=true;
                web.NewWindowRequested += (s,e)=> e.Handled=true;
                web.NavigationStarting += (s,e)=> {if(e.Uri!=Home || armed || e.IsRedirected)e.Cancel=true;};
                web.FrameNavigationStarting += (s,e)=> e.Cancel=true;
                web.AddWebResourceRequestedFilter("*",CoreWebView2WebResourceContext.All);
                web.WebResourceRequested += Resource;
                web.Navigate(Home);
                while(!done) {
                    await Task.Delay(120);
                    if(done)return;
                    if(web.Source!=Home)continue;
                    string state=await Run(Ready);
                    if(state=="Loading" || state=="null")continue;
                    if(state!="Ready" && state!="Online"){Finish(state=="Challenge"?"Challenge":"Unsupported");return;}
                    if(inspect || rehearse){
                        var route=new WindowsCampusRouteProvider().GetRoute();
                        ip=route.SourceIPv4; index=route.InterfaceIndex.ToString();
                    }
                    if(!fixture){
                        string pageIp=await Run("term.ip");
                        if(pageIp=="" || pageIp=="null") continue;
                        if(pageIp!=ip){Finish("RouteChanged");return;}
                    }
                    if(inspect){Finish(state);return;}
                    if(!SameRoute()){Finish("RouteChanged");return;}
                    string user, password;
                    if(fixture && !pipeTest){user="sample+id@example.com";password="p&\\'!\u5bc6\u7801";ip="127.0.0.1";}
                    else if(rehearse){user="sample@example.invalid"; password="sample-only";}
                    else {
                        Console.WriteLine("Ready");
                        Console.Out.Flush();
                        user=Encoding.UTF8.GetString(Convert.FromBase64String(Console.ReadLine()));
                        password=Encoding.UTF8.GetString(Convert.FromBase64String(Console.ReadLine()));
                    }
                    if(done || web.Source!=Home || user.Length==0 || password.Length==0){Finish("InvalidInput");return;}
                    armed=true;
                    string input = new JavaScriptSerializer().Serialize(new {user,password,ip});
                    user=password=null;
                    string started=await Run(Submit+"("+input+")");
                    input=null;
                    if(started!="Started"){Finish(started=="Unsafe"?"RouteChanged":"Unsupported");return;}
                    while(!done){
                        await Task.Delay(90);
                        if(done)return;
                        string result=await Run("window.__ahuResult");
                        if(!sent || result=="Pending")continue;
                        terminalResult=requests==1 && (result=="Accepted" || result=="AlreadyOnline" || result=="Rejected")
                            ? result : "NoReply";
                        if(!fixture || pipeTest) {
                            try {
                                string reply=PortalReply.Seal(await ReadMessage());
                                if(!done && reply.Length>0) Console.WriteLine("Reply:"+reply);
                            } catch { /* Classification remains valid if the text cannot be retrieved. */ }
                        }
                        Finish(terminalResult);
                    }
                }
            } catch {Finish(sent?"NoReply":"PortalUnavailable");}
        }
    }
}
