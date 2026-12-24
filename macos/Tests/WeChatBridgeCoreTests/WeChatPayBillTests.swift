import Foundation
import Testing
@testable import WeChatBridgeCore
import zlib

@Suite("WeChatPayBill")
struct WeChatPayBillTests {
    private static let beijing = TimeZone(secondsFromGMT: 8 * 3600)!

    @Test("解析真实结构的微信支付账单 .xlsx（共享字符串 + Excel 序列日期 + 退款流水过滤）")
    func parsesRealStyleXlsx() throws {
        let xlsx = makeStoredZip([
            "xl/workbook.xml": Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                      xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
              <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets>
            </workbook>
            """.utf8),
            "xl/_rels/workbook.xml.rels": Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
            </Relationships>
            """.utf8),
            "xl/sharedStrings.xml": Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="24" uniqueCount="24">
              <si><t>微信支付账单明细</t></si>
              <si><t>微信昵称：[重啓]</t></si>
              <si><t>交易时间</t></si>
              <si><t>交易类型</t></si>
              <si><t>交易对方</t></si>
              <si><t>商品</t></si>
              <si><t>收/支</t></si>
              <si><t>金额(元)</t></si>
              <si><t>支付方式</t></si>
              <si><t>当前状态</t></si>
              <si><t>交易单号</t></si>
              <si><t>商户单号</t></si>
              <si><t>微信红包（单发）</t></si>
              <si><t>发给西瓜虫</t></si>
              <si><t>/</t></si>
              <si><t>支出</t></si>
              <si><t>零钱</t></si>
              <si><t>支付成功</t></si>
              <si><t>100003980126122300022111797139164604</t></si>
              <si><t>1000039801202612236226650746269</t></si>
              <si><t>微信红包-退款</t></si>
              <si><t>收入</t></si>
              <si><t>已全额退款</t></si>
              <si><t>发给吴谨 (Destiny)</t></si>
            </sst>
            """.utf8),
            "xl/worksheets/sheet1.xml": Data("""
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
              <row r="1"><c r="A1" t="s"><v>0</v></c></row>
              <row r="2"><c r="A2" t="s"><v>1</v></c></row>
              <row r="18">
                <c r="A18" t="s"><v>2</v></c><c r="B18" t="s"><v>3</v></c><c r="C18" t="s"><v>4</v></c>
                <c r="D18" t="s"><v>5</v></c><c r="E18" t="s"><v>6</v></c><c r="F18" t="s"><v>7</v></c>
                <c r="G18" t="s"><v>8</v></c><c r="H18" t="s"><v>9</v></c><c r="I18" t="s"><v>10</v></c>
                <c r="J18" t="s"><v>11</v></c>
              </row>
              <row r="19">
                <c r="A19"><v>\(excelSerial(2026, 12, 23, 16, 1, 40))</v></c>
                <c r="B19" t="s"><v>12</v></c><c r="C19" t="s"><v>13</v></c><c r="D19" t="s"><v>14</v></c>
                <c r="E19" t="s"><v>15</v></c><c r="F19"><v>1</v></c><c r="G19" t="s"><v>16</v></c>
                <c r="H19" t="s"><v>17</v></c><c r="I19" t="s"><v>18</v></c><c r="J19" t="s"><v>19</v></c>
              </row>
              <row r="26">
                <c r="A26" t="inlineStr"><is><t>2026-11-25 19:42:53</t></is></c>
                <c r="B26" t="s"><v>20</v></c><c r="C26" t="s"><v>14</v></c><c r="D26" t="s"><v>14</v></c>
                <c r="E26" t="s"><v>21</v></c><c r="F26" t="inlineStr"><is><t>¥200.00</t></is></c>
                <c r="G26" t="s"><v>16</v></c><c r="H26" t="s"><v>22</v></c>
                <c r="I26" t="inlineStr"><is><t>1000039801202611246074925155019</t></is></c>
              </row>
              <row r="27">
                <c r="A27" t="inlineStr"><is><t>2026-11-24 19:42:50</t></is></c>
                <c r="B27" t="s"><v>12</v></c><c r="C27" t="s"><v>23</v></c><c r="D27" t="s"><v>14</v></c>
                <c r="E27" t="s"><v>15</v></c><c r="F27" t="inlineStr"><is><t>¥200.00</t></is></c>
                <c r="G27" t="s"><v>16</v></c><c r="H27" t="s"><v>22</v></c>
                <c r="I27" t="inlineStr"><is><t>100003980126112400053112304005310604</t></is></c>
                <c r="J27" t="inlineStr"><is><t>1000039801202611246074925155019</t></is></c>
              </row>
            </sheetData></worksheet>
            """.utf8),
        ])

        let parsed = try WeChatPayBillParser.parse(xlsx, extensionHint: "xlsx")
        #expect(parsed.accountNickname == "重啓")
        #expect(parsed.totalBillRows == 3)
        #expect(parsed.refundRowsSkipped == 1)
        #expect(parsed.entries.count == 2)

        #expect(parsed.entries[0].counterparty == "西瓜虫")
        #expect(parsed.entries[0].direction == .sent)
        #expect(parsed.entries[0].amountCents == 100)
        #expect(parsed.entries[0].formattedAmount == "¥1.00")
        #expect(parsed.entries[0].isRefunded == false)

        #expect(parsed.entries[1].counterparty == "吴谨 (Destiny)")
        #expect(parsed.entries[1].amountCents == 20_000)
        #expect(parsed.entries[1].isRefunded == true)
    }

    @Test("回填发出、延迟领取和退款红包，并保证幂等与增量合并去重兼容")
    func backfillsAndPreservesMergeDeduplication() throws {
        let billData = WeChatPayBillStoreData(
            accountNickname: "重啓",
            entries: [
                WeChatRedPacketEntry(
                    transactionTime: makeBeijingDate(2026, 12, 23, 16, 1, 40),
                    transactionType: "微信红包（单发）",
                    counterparty: "西瓜虫",
                    rawCounterparty: "发给西瓜虫",
                    direction: .sent,
                    amountCents: 100,
                    status: "支付成功",
                    transactionId: "tx-1",
                    merchantOrderId: "m-1",
                    isGroup: false
                ),
                WeChatRedPacketEntry(
                    transactionTime: makeBeijingDate(2026, 12, 23, 16, 18, 10),
                    transactionType: "微信红包（单发）",
                    counterparty: "西瓜虫",
                    rawCounterparty: "西瓜虫",
                    direction: .received,
                    amountCents: 888,
                    status: "已存入零钱",
                    transactionId: "tx-2",
                    merchantOrderId: "m-2",
                    isGroup: false
                ),
            ]
        )

        let note = """
        ---
        title: "西瓜虫"
        source: WeChat
        chat: "西瓜虫"
        exported: 2026-12-23 16:05
        messages: 3
        ---

        # 西瓜虫

        > 来源：微信

        ## 聊天记录

        **重啓** · 2026-12-23 16:01

        [微信红包] 测试红包

        **西瓜虫** · 2026-12-23 16:02

        [微信红包] 回礼

        **重啓** · 2026-12-23 16:03

        你收一下
        """

        let first = RedPacketBackfill.applyToMarkdown(
            note,
            billData: billData,
            chatNameHint: "西瓜虫",
            timeZone: Self.beijing
        )
        #expect(first.matchedCount == 2)
        #expect(first.markdown.contains("[微信红包] 测试红包（红包实际金额：¥1.00）"))
        #expect(first.markdown.contains("[微信红包] 回礼（红包实际金额：¥8.88）"))

        let second = RedPacketBackfill.applyToMarkdown(
            first.markdown,
            billData: billData,
            chatNameHint: "西瓜虫",
            timeZone: Self.beijing
        )
        #expect(second.matchedCount == 0)
        #expect(second.alreadyFilledCount == 2)
        #expect(second.markdown == first.markdown)

        let rawText = "·重啓\n2026年12月23日 16:01\n[微信红包] 测试红包\n\n·西瓜虫\n2026年12月23日 16:02\n[微信红包] 回礼\n"
        let transcript = WeChatNativeArchive.Transcript(
            path: "聊天记录.txt",
            body: rawText,
            records: try WeChatTranscriptRecord.parse(rawText, timeZone: Self.beijing)
        )
        let outcome = MarkdownNote.merge(
            existingMarkdown: first.markdown,
            transcript: transcript,
            chatName: "西瓜虫",
            sceneName: nil,
            mergedAt: makeBeijingDate(2026, 12, 23, 17, 0, 0),
            timeZone: Self.beijing
        )
        #expect(outcome == .nothingNew)
    }

    @Test("KnowledgeDelivery 导出时自动使用已导入的红包账单补全金额")
    func knowledgeDeliveryAutoBackfills() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("wechatkb-bill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storeDir = tempDir.appendingPathComponent("store", isDirectory: true)
        let billURL = tempDir.appendingPathComponent("bill.csv")
        let csv = """
        微信昵称：[重啓],,,,,,,,,,
        交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注
        2026-12-23 16:01:40,微信红包（单发）,发给西瓜虫,/,支出,¥1.00,零钱,支付成功,tx-1,m-1,/
        """
        try Data(csv.utf8).write(to: billURL)

        let store = WeChatRedPacketStore(directoryURL: storeDir)
        let imported = try store.importFile(at: billURL)
        #expect(imported.addedCount == 1)

        let zipURL = tempDir.appendingPathComponent("forward.zip")
        let zipData = makeStoredZip([
            "聊天记录.txt": Data("·重啓\n2026年12月23日 16:01\n[微信红包] 测试红包\n".utf8),
        ])
        try zipData.write(to: zipURL)

        let outRoot = tempDir.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

        let result = try KnowledgeDelivery.deliverDetailed(
            urls: [zipURL],
            folderPath: outRoot.path,
            subfolder: "微信流",
            chatName: "西瓜虫",
            sceneName: nil,
            timeZone: Self.beijing,
            redPacketStore: store
        )

        #expect(result.markdownURLs.count == 1)
        let content = try String(contentsOf: result.markdownURLs[0], encoding: .utf8)
        #expect(content.contains("[微信红包] 测试红包（红包实际金额：¥1.00）"))
    }

    // MARK: - Helpers

    private func makeBeijingDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.beijing
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func excelSerial(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> String {
        let base = makeBeijingDate(1899, 12, 30, 0, 0, 0)
        let target = makeBeijingDate(year, month, day, hour, minute, second)
        let days = target.timeIntervalSince(base) / 86_400.0
        return String(format: "%.10f", days)
    }

    /// 构造标准无压缩（STORE）ZIP，供测试 `.xlsx` 与微信归档。
    private func makeStoredZip(_ files: [String: Data]) -> Data {
        var archive = Data()
        var centralDirectory = Data()
        let ordered = files.keys.sorted()

        func appendUInt16(_ target: inout Data, _ value: UInt16) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { target.append(contentsOf: $0) }
        }
        func appendUInt32(_ target: inout Data, _ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { target.append(contentsOf: $0) }
        }

        for name in ordered {
            let content = files[name]!
            let nameData = Data(name.utf8)
            let offset = UInt32(archive.count)
            let crc = content.withUnsafeBytes { raw -> UInt32 in
                let ptr = raw.bindMemory(to: Bytef.self).baseAddress
                return UInt32(crc32(0, ptr, uInt(content.count)))
            }

            // Local file header
            appendUInt32(&archive, 0x04034b50)
            appendUInt16(&archive, 20)
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0) // store
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0)
            appendUInt32(&archive, crc)
            appendUInt32(&archive, UInt32(content.count))
            appendUInt32(&archive, UInt32(content.count))
            appendUInt16(&archive, UInt16(nameData.count))
            appendUInt16(&archive, 0)
            archive.append(nameData)
            archive.append(content)

            // Central directory header
            appendUInt32(&centralDirectory, 0x02014b50)
            appendUInt16(&centralDirectory, 20)
            appendUInt16(&centralDirectory, 20)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt32(&centralDirectory, crc)
            appendUInt32(&centralDirectory, UInt32(content.count))
            appendUInt32(&centralDirectory, UInt32(content.count))
            appendUInt16(&centralDirectory, UInt16(nameData.count))
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt16(&centralDirectory, 0)
            appendUInt32(&centralDirectory, 0)
            appendUInt32(&centralDirectory, offset)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        archive.append(centralDirectory)

        // End of central directory
        appendUInt32(&archive, 0x06054b50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, UInt16(ordered.count))
        appendUInt16(&archive, UInt16(ordered.count))
        appendUInt32(&archive, UInt32(centralDirectory.count))
        appendUInt32(&archive, cdOffset)
        appendUInt16(&archive, 0)
        return archive
    }
}
