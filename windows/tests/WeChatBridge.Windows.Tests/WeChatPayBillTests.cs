using System.IO.Compression;
using System.Text;
using WeChatBridge.Windows.Core;

namespace WeChatBridge.Windows.Tests;

public sealed class WeChatPayBillTests
{
    private static readonly TimeZoneInfo BeijingZone =
        TimeZoneInfo.CreateCustomTimeZone("CST+8", TimeSpan.FromHours(8), "UTC+08:00", "UTC+08:00");

    [Fact]
    public void ParsesRealStyleXlsxWithSharedStringsSerialDatesAndRefundStatus()
    {
        // 还原微信官方导出的 .xlsx 结构：包含共享字符串、Excel 序列日期、数值金额、退款流水行与普通商户消费。
        var xlsx = BuildXlsx(
        [
            [CellText("微信支付账单明细")],
            [CellText("微信昵称：[重啓]")],
            [CellText("起始时间：[2026-11-24 00:00:00] 终止时间：[2026-12-24 11:45:22]")],
            [CellText("交易时间"), CellText("交易类型"), CellText("交易对方"), CellText("商品"), CellText("收/支"), CellText("金额(元)"), CellText("支付方式"), CellText("当前状态"), CellText("交易单号"), CellText("商户单号"), CellText("备注")],
            // 2026-12-23 16:01:40 的 Excel 序列日期 + 纯数值金额 1.00
            [CellSerialDate(2026, 12, 23, 16, 1, 40), CellText("微信红包（单发）"), CellText("发给西瓜虫"), CellText("/"), CellText("支出"), CellNumber("1"), CellText("零钱"), CellText("支付成功"), CellText("100003980126122300022111797139164604"), CellText("1000039801202612236226650746269"), CellText("/")],
            // 商户消费：应被忽略
            [CellText("2026-12-15 16:49:19"), CellText("商户消费"), CellText("测试商户"), CellText("订单"), CellText("支出"), CellText("¥10.00"), CellText("零钱"), CellText("支付成功"), CellText("4500000497202612151109589053"), CellText("03112612156055536014862"), CellText("/")],
            // 退款流水行：应跳过，不作为聊天里的红包记录
            [CellText("2026-11-25 19:42:53"), CellText("微信红包-退款"), CellText("/"), CellText("/"), CellText("收入"), CellText("¥200.00"), CellText("储蓄卡"), CellText("已全额退款"), CellText("1000039801202611246074925155019"), CellText(""), CellText("/")],
            // 被全额退款的原发红包行
            [CellText("2026-11-24 19:42:50"), CellText("微信红包（单发）"), CellText("发给吴谨 (Destiny)"), CellText("/"), CellText("支出"), CellText("¥200.00"), CellText("储蓄卡"), CellText("已全额退款"), CellText("100003980126112400053112304005310604"), CellText("1000039801202611246074925155019"), CellText("/")],
            // 收到红包（带千分位）
            [CellText("2026-12-23 18:10:05"), CellText("微信红包（单发）"), CellText("西瓜虫"), CellText("/"), CellText("收入"), CellText("¥1,234.56"), CellText("零钱"), CellText("已存入零钱"), CellText("100003980126122399999999"), CellText("m-999"), CellText("/")],
        ]);

        var parsed = WeChatPayBillParser.Parse(xlsx, ".xlsx");

        Assert.Equal("重啓", parsed.AccountNickname);
        Assert.Equal(5, parsed.TotalBillRows);
        Assert.Equal(1, parsed.RefundRowsSkipped);
        Assert.Equal(3, parsed.Entries.Count);

        var first = parsed.Entries[0];
        Assert.Equal(new DateTimeOffset(2026, 12, 23, 16, 1, 40, TimeSpan.FromHours(8)), first.TransactionTime);
        Assert.Equal("西瓜虫", first.Counterparty);
        Assert.Equal(WeChatRedPacketDirection.Sent, first.Direction);
        Assert.Equal(100, first.AmountCents);
        Assert.Equal("¥1.00", first.FormattedAmount);
        Assert.False(first.IsRefunded);

        var second = parsed.Entries[1];
        Assert.Equal("吴谨 (Destiny)", second.Counterparty);
        Assert.Equal(20000, second.AmountCents);
        Assert.True(second.IsRefunded);

        var third = parsed.Entries[2];
        Assert.Equal("西瓜虫", third.Counterparty);
        Assert.Equal(WeChatRedPacketDirection.Received, third.Direction);
        Assert.Equal(123456, third.AmountCents);
        Assert.Equal("¥1234.56", third.FormattedAmount);
    }

    [Fact]
    public void ParsesCsvBillAndMarksRefundByMerchantOrderId()
    {
        var csv = """
            微信支付账单明细,,,,,,,,
            微信昵称：[重啓],,,,,,,,
            交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注
            2026-12-23 16:01:40,微信红包（单发）,发给西瓜虫,/,支出,¥1.00,零钱,支付成功,tx-1,m-1,/
            2026-12-24 16:01:45,微信红包-退款,/,/,收入,¥1.00,零钱,已全额退款,m-1,,/
            """;

        var parsed = WeChatPayBillParser.Parse(Encoding.UTF8.GetBytes(csv), ".csv");

        Assert.Equal("重啓", parsed.AccountNickname);
        Assert.Single(parsed.Entries);
        Assert.True(parsed.Entries[0].IsRefunded);
        Assert.Equal("已退款", parsed.Entries[0].Status);
    }

    [Fact]
    public void BackfillsSentReceivedRefundedRedPacketsAndRemainsIdempotentOnMerge()
    {
        var billData = new WeChatPayBillStoreData
        {
            AccountNickname = "重啓",
            Entries =
            [
                new WeChatRedPacketEntry(
                    new DateTimeOffset(2026, 12, 23, 16, 1, 40, TimeSpan.FromHours(8)),
                    "微信红包（单发）", "西瓜虫", "发给西瓜虫",
                    WeChatRedPacketDirection.Sent, 100, "支付成功", "tx-sent-1", "m-1", false),
                new WeChatRedPacketEntry(
                    new DateTimeOffset(2026, 12, 23, 16, 18, 12, TimeSpan.FromHours(8)),
                    "微信红包（单发）", "西瓜虫", "西瓜虫",
                    WeChatRedPacketDirection.Received, 888, "已存入零钱", "tx-recv-1", "m-2", false),
                new WeChatRedPacketEntry(
                    new DateTimeOffset(2026, 11, 24, 19, 42, 50, TimeSpan.FromHours(8)),
                    "微信红包（单发）", "吴谨 (Destiny)", "发给吴谨 (Destiny)",
                    WeChatRedPacketDirection.Sent, 20000, "已全额退款", "tx-refund-1", "m-3", false),
            ],
        };

        var note = """
            ---
            title: "西瓜虫的聊天"
            source: WeChat
            chat: "西瓜虫"
            exported: 2026-12-23 16:05
            messages: 3
            ---

            # 西瓜虫的聊天

            > 来源：微信

            ## 聊天记录

            **重啓** · 2026-12-23 16:01

            [微信红包] 测试红包

            **西瓜虫** · 2026-12-23 16:02

            [微信红包] 回礼

            **重啓** · 2026-12-23 16:03

            你收一下
            """;

        var (firstPass, matched, alreadyFilled, unmatched) = RedPacketBackfill.ApplyToMarkdown(
            note, billData, chatNameHint: "西瓜虫", timeZone: BeijingZone);

        Assert.Equal(2, matched);
        Assert.Equal(0, alreadyFilled);
        Assert.Equal(0, unmatched);
        Assert.Contains("[微信红包] 测试红包（红包实际金额：¥1.00）", firstPass);
        // 收到红包支持在对方发出后延迟 16 分钟才拆包
        Assert.Contains("[微信红包] 回礼（红包实际金额：¥8.88）", firstPass);

        // 幂等性：再次执行不会重复追加金额后缀
        var (secondPass, matched2, already2, unmatched2) = RedPacketBackfill.ApplyToMarkdown(
            firstPass, billData, chatNameHint: "西瓜虫", timeZone: BeijingZone);
        Assert.Equal(0, matched2);
        Assert.Equal(2, already2);
        Assert.Equal(0, unmatched2);
        Assert.Equal(firstPass, secondPass);

        // 增量合并兼容性：再次合并包含同一条未带金额原文的转发，不会重复追加消息
        var rawTranscriptText = "·重啓\n2026年12月23日 16:01\n[微信红包] 测试红包\n\n·西瓜虫\n2026年12月23日 16:02\n[微信红包] 回礼\n";
        var transcript = new WeChatNativeArchive.Transcript(
            "聊天记录.txt",
            rawTranscriptText,
            WeChatTranscriptRecord.Parse(rawTranscriptText, BeijingZone));
        var outcome = ObsidianNote.TryMerge(
            firstPass, transcript, attachments: null, archiveName: "dup.zip",
            chatName: "西瓜虫", sceneName: null,
            mergedAt: new DateTimeOffset(2026, 12, 23, 17, 0, 0, TimeSpan.FromHours(8)),
            out _, timeZone: BeijingZone);
        Assert.Equal(ObsidianNote.MergeOutcome.NothingNew, outcome);
    }

    [Fact]
    public void BackfillsDirectoryWithRefundStatusAndConsumesBillOnce()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), "wechatkb-bill-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempDir);
        try
        {
            var chatDir = Path.Combine(tempDir, "吴谨");
            Directory.CreateDirectory(chatDir);
            var notePath = Path.Combine(chatDir, "吴谨.md");
            File.WriteAllText(notePath, """
                ---
                title: "吴谨"
                source: WeChat
                chat: "吴谨"
                exported: 2026-11-24 20:00
                messages: 1
                ---

                # 吴谨

                ## 聊天记录

                **重啓** · 2026-11-24 19:42

                [微信红包] 恭喜发财
                """, new UTF8Encoding(false));

            var billData = new WeChatPayBillStoreData
            {
                AccountNickname = "重啓",
                Entries =
                [
                    new WeChatRedPacketEntry(
                        new DateTimeOffset(2026, 11, 24, 19, 42, 50, TimeSpan.FromHours(8)),
                        "微信红包（单发）", "吴谨 (Destiny)", "发给吴谨 (Destiny)",
                        WeChatRedPacketDirection.Sent, 20000, "已全额退款", "tx-refund-1", "m-3", false),
                ],
            };

            var summary = RedPacketBackfill.BackfillDirectories([tempDir], billData, BeijingZone);

            Assert.Equal(1, summary.ScannedFiles);
            Assert.Equal(1, summary.UpdatedFiles);
            Assert.Equal(1, summary.MatchedMessages);
            Assert.Contains("[微信红包] 恭喜发财（红包实际金额：¥200.00，已全额退款）", File.ReadAllText(notePath));
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public void StoreMergesByTransactionIdAndDeliveryAutoBackfills()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), "wechatkb-store-test-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tempDir);
        try
        {
            var configDir = Path.Combine(tempDir, "config");
            var vaultDir = Path.Combine(tempDir, "vault");
            Directory.CreateDirectory(vaultDir);

            var billPath = Path.Combine(tempDir, "bill.csv");
            File.WriteAllText(billPath, """
                微信昵称：[重啓],,,,,,,,,,
                交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注
                2026-12-23 16:01:40,微信红包（单发）,发给西瓜虫,/,支出,¥1.00,零钱,支付成功,tx-1,m-1,/
                """, new UTF8Encoding(true));

            var store = new WeChatRedPacketStore(configDir);
            var (_, merged1, added1) = store.ImportFile(billPath);
            Assert.Equal(1, added1);
            Assert.Single(merged1.Entries);

            // 重复导入同一份账单，按交易单号去重不翻倍
            var (_, merged2, added2) = store.ImportFile(billPath);
            Assert.Equal(0, added2);
            Assert.Single(merged2.Entries);

            // 构造微信原生归档 ZIP，验证 KnowledgeDelivery.Deliver 自动补全红包金额。
            // 微信聊天文本使用本机时区渲染，账单时间为 UTC+08:00，这里按本机时区换算时间以确保在 UTC 的 CI Runner 上也能稳定匹配。
            var billTimeLocal = TimeZoneInfo.ConvertTime(
                new DateTimeOffset(2026, 12, 23, 16, 1, 40, TimeSpan.FromHours(8)),
                TimeZoneInfo.Local);
            var zipPath = Path.Combine(tempDir, "forward.zip");
            using (var zip = ZipFile.Open(zipPath, ZipArchiveMode.Create))
            {
                var entry = zip.CreateEntry("聊天记录.txt");
                using var writer = new StreamWriter(entry.Open(), new UTF8Encoding(false));
                writer.Write($"·重啓\n{billTimeLocal:yyyy}年{billTimeLocal.Month}月{billTimeLocal.Day}日 {billTimeLocal:HH:mm}\n[微信红包] 测试红包\n");
            }

            var written = KnowledgeDelivery.Deliver(
                [zipPath], vaultDir, "微信流", chatName: "西瓜虫", sceneName: null, configDirectory: configDir);

            Assert.Single(written);
            Assert.Equal(Path.Combine(vaultDir, "微信流", "西瓜虫", "西瓜虫.md"), written[0]);
            Assert.Empty(Directory.GetFiles(vaultDir, "*.zip", SearchOption.AllDirectories));
            var content = File.ReadAllText(written[0]);
            Assert.Contains("[微信红包] 测试红包（红包实际金额：¥1.00）", content);
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    private sealed record XlsxCellSpec(string Value, bool IsSharedString);

    private static XlsxCellSpec CellText(string text) => new(text, IsSharedString: true);

    private static XlsxCellSpec CellNumber(string numeric) => new(numeric, IsSharedString: false);

    private static XlsxCellSpec CellSerialDate(int year, int month, int day, int hour, int minute, int second)
    {
        var dt = new DateTime(year, month, day, hour, minute, second, DateTimeKind.Unspecified);
        var serial = (dt - new DateTime(1899, 12, 30, 0, 0, 0, DateTimeKind.Unspecified)).TotalDays;
        return new XlsxCellSpec(serial.ToString("R", System.Globalization.CultureInfo.InvariantCulture), IsSharedString: false);
    }

    private static byte[] BuildXlsx(IReadOnlyList<IReadOnlyList<XlsxCellSpec>> rows)
    {
        var sharedStrings = new List<string>();
        var sharedIndex = new Dictionary<string, int>(StringComparer.Ordinal);
        int Intern(string text)
        {
            if (!sharedIndex.TryGetValue(text, out var idx))
            {
                idx = sharedStrings.Count;
                sharedStrings.Add(text);
                sharedIndex[text] = idx;
            }
            return idx;
        }

        var sheetSb = new StringBuilder();
        sheetSb.Append("""<?xml version="1.0" encoding="UTF-8" standalone="yes"?>""");
        sheetSb.Append("""<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>""");
        for (var r = 0; r < rows.Count; r++)
        {
            var rowNum = r + 1;
            sheetSb.Append($"<row r=\"{rowNum}\">");
            for (var c = 0; c < rows[r].Count; c++)
            {
                var cell = rows[r][c];
                var colLetter = ((char)('A' + c)).ToString();
                if (cell.IsSharedString)
                {
                    var idx = Intern(cell.Value);
                    sheetSb.Append($"<c r=\"{colLetter}{rowNum}\" t=\"s\"><v>{idx}</v></c>");
                }
                else
                {
                    var escaped = System.Security.SecurityElement.Escape(cell.Value) ?? string.Empty;
                    sheetSb.Append($"<c r=\"{colLetter}{rowNum}\"><v>{escaped}</v></c>");
                }
            }
            sheetSb.Append("</row>");
        }
        sheetSb.Append("</sheetData></worksheet>");

        var ssSb = new StringBuilder();
        ssSb.Append("""<?xml version="1.0" encoding="UTF-8" standalone="yes"?>""");
        ssSb.Append($"""<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="{sharedStrings.Count}" uniqueCount="{sharedStrings.Count}">""");
        foreach (var s in sharedStrings)
        {
            var escaped = System.Security.SecurityElement.Escape(s) ?? string.Empty;
            ssSb.Append($"<si><t>{escaped}</t></si>");
        }
        ssSb.Append("</sst>");

        using var ms = new MemoryStream();
        using (var zip = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
        {
            WriteEntry(zip, "xl/workbook.xml", """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
                  <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets>
                </workbook>
                """);
            WriteEntry(zip, "xl/_rels/workbook.xml.rels", """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
                </Relationships>
                """);
            WriteEntry(zip, "xl/sharedStrings.xml", ssSb.ToString());
            WriteEntry(zip, "xl/worksheets/sheet1.xml", sheetSb.ToString());
        }
        return ms.ToArray();
    }

    private static void WriteEntry(ZipArchive zip, string path, string content)
    {
        var entry = zip.CreateEntry(path);
        using var writer = new StreamWriter(entry.Open(), new UTF8Encoding(false));
        writer.Write(content);
    }
}
