using Microsoft.SqlServer.Server;
using System;
using System.Collections;
using System.Collections.Generic;
using System.Data.SqlTypes;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Mail;
using System.Net.Mime;
using System.Reflection;
using System.Text;

namespace AxialSqlClrToolkit
{
    public static class EmailSender
    {
        [SqlProcedure]
        public static void SendEmail(
            SqlString fromName,
            SqlString fromAddress,
            SqlString toAddress,
            SqlString replyToAddress,
            SqlString importance,
            SqlString subject,
            SqlString body,
            SqlString smtpServer,
            SqlString username,
            SqlString password,
            SqlInt32 smtpPort,
            SqlString emailReference,
            SqlString additionalHeaders)
        {
            SendEmailEx(
                fromName,
                fromAddress,
                toAddress,
                replyToAddress,
                importance,
                subject,
                body,
                smtpServer,
                username,
                password,
                smtpPort,
                emailReference,
                additionalHeaders,
                SqlString.Null);
        }

        [SqlProcedure]
        public static void SendEmailEx(
            SqlString fromName,
            SqlString fromAddress,
            SqlString toAddress,
            SqlString replyToAddress,
            SqlString importance,
            SqlString subject,
            SqlString body,
            SqlString smtpServer,
            SqlString username,
            SqlString password,
            SqlInt32 smtpPort,
            SqlString emailReference,
            SqlString additionalHeaders,
            SqlString inlineImages)
        {
            foreach (var field in new[] { fromName, fromAddress, toAddress, replyToAddress,
                                          subject, emailReference, additionalHeaders, smtpServer })
            {
                if (!field.IsNull && field.Value.IndexOfAny(new[] { '\r', '\n' }) >= 0)
                    throw new ArgumentException("Mail headers and server must be single-line values.");
            }
            if (username.IsNull != password.IsNull)
                throw new ArgumentException("Supply both SMTP credentials or neither.");
            if (smtpServer.IsNull || string.IsNullOrWhiteSpace(smtpServer.Value))
                throw new ArgumentException("SMTP server is required.");

            try
            {
                using (SmtpClient client = new SmtpClient(smtpServer.Value))
                {
                    client.Port = smtpPort.IsNull ? 25 : smtpPort.Value;

                    if (!username.IsNull && !password.IsNull)
                    {
                        client.Credentials = new NetworkCredential(username.Value, password.Value);
                    }

                    // Preserve anonymous relay support. Never send credentials without STARTTLS.
                    client.EnableSsl = !username.IsNull || client.Port == 587;

                    using (MailMessage mail = new MailMessage())
                    {
                        mail.From = new MailAddress(fromAddress.Value, fromName.IsNull ? string.Empty : fromName.Value);
                        mail.Subject = subject.IsNull ? string.Empty : subject.Value;

                        // Split the toAddress by ';' and add each address to the To collection
                        string[] toAddresses = SplitAddresses(toAddress.IsNull ? string.Empty : toAddress.Value);
                        foreach (string address in toAddresses)
                        {
                            mail.To.Add(address);
                        }

                        // Protect replyToAddress: if multiple addresses are passed, use the first one only
                        string firstReplyTo = GetFirstAddress(replyToAddress.IsNull ? null : replyToAddress.Value);
                        if (!string.IsNullOrWhiteSpace(firstReplyTo))
                        {
                            mail.ReplyToList.Add(new MailAddress(firstReplyTo));
                        }

                        // Set the importance
                        if (!importance.IsNull && !string.IsNullOrEmpty(importance.Value))
                        {
                            switch (importance.Value.Trim().ToLowerInvariant())
                            {
                                case "high":
                                    mail.Priority = MailPriority.High;
                                    break;
                                case "low":
                                    mail.Priority = MailPriority.Low;
                                    break;
                                default:
                                    mail.Priority = MailPriority.Normal;
                                    break;
                            }
                        }

                        if (!emailReference.IsNull && !string.IsNullOrWhiteSpace(emailReference.Value))
                        {
                            mail.Headers.Add("References", emailReference.Value);
                            mail.Headers.Add("In-Reply-To", emailReference.Value);
                        }

                        // Additional custom headers
                        if (!additionalHeaders.IsNull && !string.IsNullOrWhiteSpace(additionalHeaders.Value))
                        {
                            AddCustomHeaders(mail, additionalHeaders.Value);
                        }

                        string htmlBody = body.IsNull ? string.Empty : body.Value;

                        // Build HTML body, optionally with inline images
                        if (!inlineImages.IsNull && !string.IsNullOrWhiteSpace(inlineImages.Value))
                        {
                            AlternateView htmlView = CreateHtmlViewWithInlineImages(htmlBody, inlineImages.Value);
                            mail.AlternateViews.Add(htmlView);
                        }
                        else
                        {
                            mail.Body = htmlBody;
                            mail.IsBodyHtml = true;
                        }

                        client.Send(mail);
                    }
                }
            }
            catch (Exception ex)
            {
                throw new ApplicationException("An error occurred while sending the email: " + ex.Message, ex);
            }
        }

        private static string[] SplitAddresses(string addresses)
        {
            if (string.IsNullOrWhiteSpace(addresses))
            {
                return new string[0];
            }

            return addresses
                .Split(new[] { ';', ',' }, StringSplitOptions.RemoveEmptyEntries)
                .Select(a => a.Trim())
                .Where(a => a.Length > 0)
                .ToArray();
        }

        private static string GetFirstAddress(string addresses)
        {
            string[] parts = SplitAddresses(addresses);
            if (parts.Length == 0)
            {
                return null;
            }

            return parts[0];
        }

        // inlineImages format:
        // cid|mimeType|base64;cid2|mimeType2|base64...
        // Example:
        // logo|image/png|iVBORw0KGgoAAAANSUhEUgAA...;banner|image/jpeg|/9j/4AAQSk...
        private static AlternateView CreateHtmlViewWithInlineImages(string htmlBody, string inlineImages)
        {
            AlternateView htmlView = AlternateView.CreateAlternateViewFromString(
                htmlBody,
                Encoding.UTF8,
                MediaTypeNames.Text.Html);

            string[] imageDefs = inlineImages.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries);

            foreach (string rawDef in imageDefs)
            {
                string def = rawDef.Trim();
                if (def.Length == 0) continue;

                string[] parts = def.Split(new[] { '|' }, 3);
                if (parts.Length != 3) continue;

                string contentId = parts[0].Trim();
                string mediaType = parts[1].Trim();
                string base64Data = parts[2].Trim();

                if (contentId.Length == 0 || mediaType.Length == 0 || base64Data.Length == 0)
                {
                    continue;
                }

                byte[] bytes;
                try
                {
                    bytes = Convert.FromBase64String(base64Data);
                }
                catch (FormatException)
                {
                    continue;
                }

                if (contentId.IndexOfAny(new[] { '\r', '\n', '<', '>' }) >= 0 ||
                    !mediaType.StartsWith("image/", StringComparison.OrdinalIgnoreCase) ||
                    mediaType.Any(c => !char.IsLetterOrDigit(c) && "-+./".IndexOf(c) < 0))
                    continue;

                MemoryStream ms = new MemoryStream(bytes);

                LinkedResource resource = new LinkedResource(ms, mediaType);
                resource.ContentId = contentId;
                resource.TransferEncoding = TransferEncoding.Base64;
                resource.ContentType.Name = contentId;

                htmlView.LinkedResources.Add(resource);
            }

            return htmlView;
        }

        // Parses "Key: Value; Another=Thing" and adds to mail.Headers
        private static void AddCustomHeaders(MailMessage mail, string headers)
        {
            var restricted = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
            {
                "Bcc", "Cc", "Content-Type", "Content-Transfer-Encoding", "Date",
                "From", "Importance", "In-Reply-To", "MIME-Version", "Priority",
                "Reply-To", "References", "Sender", "Subject", "To"
            };

            string[] pairs = headers.Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries);

            foreach (string rawPair in pairs)
            {
                string pair = rawPair.Trim();
                if (pair.Length == 0) continue;

                int sep = pair.IndexOfAny(new[] { ':', '=' });

                if (sep <= 0 || sep >= pair.Length - 1) continue;

                string name = pair.Substring(0, sep).Trim();
                string value = pair.Substring(sep + 1).Trim();

                if (name.Length == 0 || value.Length == 0) continue;
                if (restricted.Contains(name)) continue;

                mail.Headers.Add(name, value);
            }
        }
    }

    public static class DiskInfo
    {
        [SqlFunction(
            DataAccess = DataAccessKind.None,
            FillRowMethodName = "FillDiskUsageRow",
            TableDefinition = "DriveLetter NVARCHAR(10), VolumeLabel NVARCHAR(256), TotalSize BIGINT, AvailableFreeSpace BIGINT"
        )]
        public static IEnumerable GetDiskUsageStats()
        {
            foreach (DriveInfo drive in DriveInfo.GetDrives())
            {
                if (drive.IsReady && drive.DriveType != DriveType.CDRom)
                {
                    yield return new DiskUsageInfo
                    {
                        DriveLetter = drive.Name,
                        VolumeLabel = drive.VolumeLabel,
                        TotalSize = drive.TotalSize,
                        AvailableFreeSpace = drive.AvailableFreeSpace
                    };
                }
            }
        }

        public static void FillDiskUsageRow(object obj, out SqlString driveLetter, out SqlString volumeLabel, out SqlInt64 totalSize, out SqlInt64 availableFreeSpace)
        {
            var diskInfo = (DiskUsageInfo)obj;
            driveLetter = new SqlString(diskInfo.DriveLetter);
            volumeLabel = new SqlString(diskInfo.VolumeLabel);
            totalSize = new SqlInt64(diskInfo.TotalSize);
            availableFreeSpace = new SqlInt64(diskInfo.AvailableFreeSpace);
        }

        private class DiskUsageInfo
        {
            public string DriveLetter { get; set; }
            public string VolumeLabel { get; set; }
            public long TotalSize { get; set; }
            public long AvailableFreeSpace { get; set; }
        }
    }


    public static class Metadata
    {
        [SqlFunction(DataAccess = DataAccessKind.None)]
        public static SqlString GetAssemblyVersion()
        {
            Version version = Assembly.GetExecutingAssembly().GetName().Version;
            return new SqlString(version.ToString());
        }
    }
}
