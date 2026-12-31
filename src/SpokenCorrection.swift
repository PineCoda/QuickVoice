import Foundation

/// Match the old and new value as a pair. The new value stays in the original string.
/// A qualifier such as “下周” or “下午” is removed only if the speaker supplies a replacement.
enum SpokenCorrection {
    private static let number = #"[0-9零〇一二两三四五六七八九十百千]{1,6}"#
    private static let numberStart = #"(?<![a-zA-Z0-9零〇一二两三四五六七八九十百千万亿第负周拜期点.．%％:：+\-])"#
    private static let marker =
        #"(?:[，,、… \t]{0,4}(?:[啊呃嗯][，,、… \t]{0,3})?不对[，,、… \t]{0,4}|[，,、…。 \t]{0,4}(?:[啊呃嗯][，,、… \t]{0,3})?我?说错了[，,、…。 \t]{0,4})(?:(?:应该是|是)[ \t]{0,2})?"#
    private static let end =
        #"(?=[ \t]{0,2}(?:$|[，,。！；]|吧|了|去|来|再|要|前|后|见|出发|开始|结束|开会|到|在|一起|把|请|帮|打|发|提交|交|做|上线|改版|吃饭|出门|发布|出差|提醒|安排|通知|给|确认|准时|取|用|送|回|走|跟|和|找|上班|下班|更新|测试|安装))"#
    private static let guards = try! NSRegularExpression(
        pattern: [
            #"不(?!对)|别|没|勿|并非|禁止|禁用|停用|反对|取消|还是|如果|假如|是否|怎么|为什么|算了|[?？]"#,
            #"(?:我在想|你说的|他写的|我以为|猜测|假设)[^，,。！？]{0,14}不对"#,
            #"不对吗|不对劲|也错|有误|。 *我?说错了 *。|编号|第[ \t]*[0-9一二三四五六七八九十]"#,
            #"[0-9][,， \u00a0\u202f][0-9]{3}|[0-9一二三四五六七八九十][ \t]{0,2}(?:至|到|~|～|[-—])[ \t]{0,2}[0-9一二三四五六七八九十]"#,
            #"(?:有|共|以下|这|那|哪|提[出到]的?|列出的?|指出的?|其中|文中|报告中|方案中)[ \t]*[0-9一二三四五六七八九十]+[ \t]*点"#,
        ].joined(separator: "|"))

    private static let clock =
        #"(?:[0-9一二两三四五六七八九十零]{1,3}[ \t]{0,2}点(?:半|一刻|三刻|[0-9一二三四五六七八九十零]{1,3}分)?|[0-2]?[0-9][:：][0-5][0-9])"#

    // An unambiguous 24-hour replacement supersedes an earlier 上午 or 下午.
    private static let absoluteHour = #"(?=(?:00|1[3-9]|2[0-3]|十[三四五六七八九]|二十[一二三]?)[ \t]{0,2}[点:：])"#
    private static let fullClock = try! NSRegularExpression(pattern: absoluteHour)

    // Only an explicit time anchor and a second clock can bridge the recognizer's
    // false sentence boundary. Keep the original punctuation until all guards pass.
    private static let clockRestart: NSRegularExpression = {
        let anchor = #"((?:凌晨|早上|上午|中午|下午|晚上|定在|约在)[ \t]{0,2})"#
        let pause = #"[ \t]{0,2}"#
        let before = pause + #"。"# + pause + #"(?:[嗯呃啊][，, \t]{0,2})?不对[，,。 \t]{0,3}"#
        let after = #"[，,][ \t]{0,2}不对[ \t]{0,2}。"# + pause
        let restart = "(?:" + before + "|" + after + ")(?:应该是|是)?" + pause
        let tail = #"(?:[。！]|$|(?:发给|转给|通知|提醒|发送|提交|开会|见面|见|出发|开始)(?!的|也|另|已经|过))"#
        return try! NSRegularExpression(
            pattern: anchor + clock + restart + "(?=" + clock + pause + tail + ")")
    }()
    private static let reported = try! NSRegularExpression(
        pattern:
            #"(?<!我)(?:说的|写的)|以为|转述|据说|提到|记成|说明了|原定|另(?:外)?一|(?:不对|说错了)[，,。 \t]{0,4}[^，,。！？]{0,8}分钟后|也错|(?:开会|出发|见面|发布|交付)的是"#
    )

    private struct Pair {
        let pattern: NSRegularExpression
        let keep: String

        init(_ old: String, _ new: String, keep: String = "") {
            pattern = try! NSRegularExpression(
                pattern: old + marker + "(?=" + new + ")", options: .caseInsensitive)
            self.keep = keep
        }
    }

    private static let rules: [Pair] = {
        let week = #"(?:周|星期|礼拜)[一二三四五六日天]"#
        // A replacement with its own qualifier must supersede the entire date.
        // Never start partway through a longer, unrecognized qualifier.
        let weekStart = #"(?<![上下这本个])"#
        let scope = #"(?:上上|下下|[上下这本])个?"#
        let relative = #"(?<!大)(?:今天|明天|昨天|大?[前后]天)"#
        let period = #"(?:凌晨|早上|上午|中午|下午|晚上)"#
        let space = #"[ \t]{0,2}"#
        let date = number + space + "[号日]"
        let month = number + space + "月" + space
        let action = #"((?:开会|出发|见面|到达|发货|下班|上线|交付|改版|吃饭|见客户|上班|出差|出门|发布|测试)?)"#
        let afterDay = #"\1"# + period + "?" + clock + "?" + end
        let units = "(张票|张照片|份文件|份报告|个文件|个项目|个版本|个小时|分钟|小时|天|次|份|张|个|条|台|件|本|人|句|轮|遍)"
        let countVerb = #"(跑|测试|买|订|打印|发送|发|复制)([ \t]{0,2})"#
        let recipient = "[小老][王李张陈刘杨黄赵吴周徐孙马朱胡郭何林罗高郑谢宋唐许韩冯邓曹彭曾肖田董袁潘于蒋蔡杜叶程苏魏吕丁沈任卢姚方]"
        let send = "(发给|交给|转给|通知|联系|转告|送给|抄送给|找|给)"
        let nameEnd = #"(?=[吧了]?(?:[。！]|$))"#
        let tool =
            "(?:Claude Code|Claude|Codex|Gemini|QuickVoice|Qwen|ChatGPT|Cursor|ComfyUI|Tailscale|DeepSeek|Firefox|Chrome|Safari|GitHub|Python|SenseVoice|Paseo|Grok|Ollama)"
        let toolEnd = #"(?=[，,。！]|$|吧|[ ]?(?:来|做|写|打开|处理|模型|帮我))"#
        let launch = #"(打开|启动|安装|使用|用|换成|测试|运行|下载|切换到)([ \t]{0,2})"#
        return [
            Pair(weekStart + "(?:" + scope + ")?" + week + action, scope + week + afterDay),
            Pair(week + action, week + afterDay),
            Pair(relative + action, relative + afterDay),
            Pair(numberStart + month + date + action, month + date + afterDay),
            Pair(numberStart + date + action, date + afterDay),
            Pair("(" + week + ")" + clock + action, clock + #"\2"# + end, keep: "$1"),
            Pair(period + space + clock + action, period + space + clock + #"\1"# + end),
            Pair(period + space + clock + action, absoluteHour + clock + #"\1"# + end),
            Pair(numberStart + clock + action, clock + #"\1"# + end),
            Pair(numberStart + number + #"[ \t]{0,2}"# + units, number + #"[ \t]{0,2}\1"# + end),
            Pair(
                countVerb + number + #"[ \t]{0,2}"# + units,
                #"\1[ \t]{0,2}"# + number + #"[ \t]{0,2}\3"# + end),
            Pair(send + recipient, #"\1"# + recipient + nameEnd),
            Pair(send + recipient, recipient + nameEnd, keep: "$1"),
            Pair(launch + tool, #"\1[ \t]{0,2}"# + tool + toolEnd),
            Pair(launch + tool, tool + toolEnd, keep: "$1$2"),
        ]
    }()

    // Keep a later "不要..." from blocking a separate correction. ASR sometimes inserts
    // a full stop on either side of 说错了, so those pauses stay with the correction.
    private static let stop = try! NSRegularExpression(
        pattern: #"(?<!说错了)。(?![ \t]*我?说错了)|[！?？；;!]"#)

    static func apply(_ text: String) -> String {
        var result = ""
        var start = text.startIndex
        let range = NSRange(location: 0, length: text.utf16.count)
        let bridges =
            text.contains("。") && text.contains("不对")
            ? clockRestart.matches(in: text, range: range) : []
        for match in stop.matches(in: text, range: range) {
            if bridges.contains(where: { NSLocationInRange(match.range.location, $0.range) }) { continue }
            guard let split = Range(match.range, in: text) else { return text }
            result += corrected(String(text[start..<split.upperBound]))
            start = split.upperBound
        }
        return result + corrected(String(text[start...]))
    }

    private static func corrected(_ sentence: String) -> String {
        var value = sentence
        // Bound the work on a noisy transcript. Leave an unresolved chain intact.
        for _ in 0..<4 {
            guard value.contains("不对") || value.contains("说错了") else { return value }
            let next = single(value)
            if next == value { return sentence }
            value = next
        }
        return sentence
    }

    private static func single(_ text: String) -> String {
        let range = NSRange(location: 0, length: text.utf16.count)
        guard guards.firstMatch(in: text, range: range) == nil,
            reported.firstMatch(in: text, range: range) == nil
        else { return text }
        if text.contains("。"), let match = clockRestart.firstMatch(in: text, range: range),
            let span = Range(match.range, in: text), let keep = Range(match.range(at: 1), in: text)
        {
            let anchor = String(text[keep])
            let newTime = NSRange(span.upperBound..., in: text)
            let omitPeriod =
                !anchor.hasPrefix("定在") && !anchor.hasPrefix("约在")
                && fullClock.firstMatch(in: text, options: .anchored, range: newTime) != nil
            return text.replacingCharacters(in: span, with: omitPeriod ? "" : anchor)
        }
        for rule in rules {
            guard let match = rule.pattern.firstMatch(in: text, range: range),
                let deletion = Range(match.range, in: text)
            else { continue }
            let prefix = rule.pattern.replacementString(
                for: match, in: text, offset: 0, template: rule.keep)
            return text.replacingCharacters(in: deletion, with: prefix)
        }
        return text
    }
}
