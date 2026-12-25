using AxialSqlClrToolkit;
using System;
using System.Data.SqlTypes;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading.Tasks;

class Program
{
    static void Check(bool success, string name)
    {
        if (!success) throw new Exception(name);
        Console.WriteLine("PASS " + name);
    }

    static readonly SqlString N = SqlString.Null;

    static void Mail(int port, bool extended, string subject = "Report", bool authenticate = false)
    {
        if (extended)
            EmailSender.SendEmailEx("Ops", "ops@example.org", "a@example.org; b@example.org,c@example.org",
                "reply@example.org;other@example.org", "high", subject, "<img src='cid:logo'>",
                "127.0.0.1", N, N, port, "<id@example.org>", "X-Test=ok; Subject: Override; Bcc: hidden@example.org",
                "bad;broken|image/png|!!!;logo|image/png|AQID");
        else
            EmailSender.SendEmail(N, "ops@example.org", "a@example.org", N, N, subject, "Hello",
                "127.0.0.1", authenticate ? new SqlString("user") : N,
                authenticate ? new SqlString("dummy") : N, port, N, N);
    }

    // Single loopback connection with no STARTTLS capability. Never relay mail.
    static string Capture(bool extended, bool auth)
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        try
        {
            var server = Task.Run(() =>
            {
                var transcript = new StringBuilder();
                using (var socket = listener.AcceptTcpClient())
                using (var stream = socket.GetStream())
                using (var reader = new StreamReader(stream))
                using (var writer = new StreamWriter(stream, Encoding.ASCII) { NewLine = "\r\n", AutoFlush = true })
                {
                    stream.ReadTimeout = 5000;
                    writer.WriteLine("220 localhost");
                    string line;
                    while ((line = reader.ReadLine()) != null)
                    {
                        transcript.AppendLine(line);
                        if (line == "QUIT") { writer.WriteLine("221 bye"); break; }
                        if (line == "DATA")
                        {
                            writer.WriteLine("354 send");
                            while ((line = reader.ReadLine()) != null && line != ".") transcript.AppendLine(line);
                        }
                        writer.WriteLine("250 OK");
                    }
                }
                return transcript.ToString().ToLowerInvariant();
            });
            bool rejected = false;
            try { Mail(((IPEndPoint)listener.LocalEndpoint).Port, extended, "Report", auth); }
            catch (ApplicationException) when (auth) { rejected = true; }
            Check(rejected == auth, "SMTP result matches TLS policy");
            if (!server.Wait(8000)) throw new TimeoutException();
            return server.Result;
        }
        finally { listener.Stop(); }
    }

    static void Main()
    {
        var identity = typeof(Metadata).Assembly.GetName();
        Check(identity.GetPublicKeyToken().Length == 8, "strong name present");
        Check(Metadata.GetAssemblyVersion().Value == identity.Version.ToString(), "assembly version");
        int count = 0;
        foreach (var row in DiskInfo.GetDiskUsageStats())
        {
            DiskInfo.FillDiskUsageRow(row, out var drive, out var label, out var total, out var free);
            if (drive.IsNull || total.Value < 0 || free.Value < 0) throw new Exception("Invalid disk row");
            count++;
        }
        Check(count > 0, "disk rows");
        try { Mail(1, false, "Report\r\nBcc: other@example.org"); throw new Exception("Header accepted"); }
        catch (ArgumentException) { Check(true, "header injection rejected"); }
        var simple = Capture(false, false);
        Check(simple.Contains("text/html") && simple.Contains("subject: report"), "HTML mail");
        var mail = Capture(true, false);
        Check(mail.Contains("a@example.org") && mail.Contains("b@example.org") && mail.Contains("c@example.org"), "recipients");
        Check(mail.Contains("reply@example.org") && !mail.Contains("other@example.org"), "reply address");
        Check(mail.Contains("x-test: ok") && !mail.Contains("override") && !mail.Contains("hidden@example.org"), "header filtering");
        Check(mail.Contains("in-reply-to: <id@example.org>") && mail.Contains("references: <id@example.org>"), "thread headers");
        Check(mail.Contains("image/png") && mail.Contains("logo") && !mail.Contains("broken"), "inline image");
        var refused = Capture(false, true);
        Check(!refused.Contains("auth ") && !refused.Contains("mail from"), "no credentials or mail sent without STARTTLS");
    }
}
